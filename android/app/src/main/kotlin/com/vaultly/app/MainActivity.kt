package com.vaultly.app

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.annotation.NonNull
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.security.KeyStore
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Vaultly 平台通道（Android 实现）。
 *
 * - secureWrite/secureRead/secureDelete：RK 经 AndroidKeyStore AES-256-GCM
 *   密钥加密后存于应用私有文件（Keystore 密钥不可导出）。
 * - authenticate：BiometricPrompt（BIOMETRIC_WEAK + 设备凭据降级）。
 * - pickFile/saveFile：SAF（ACTION_OPEN_DOCUMENT / ACTION_CREATE_DOCUMENT）。
 * - shareFile：FileProvider + ACTION_SEND。
 * - scanQrCode：全屏扫码页（ScannerActivity，CameraX + ZXing，features/0004）。
 * - openAppSettings：系统应用设置页（相机权限被拒后的引导入口）。
 */
class MainActivity : FlutterFragmentActivity() {
    private val channelName = "vaultly/platform"
    private val keystoreAlias = "vaultly_rk_wrapping"
    private val secureFileName = "secure_store.bin"

    // SAF / 扫码回调间共享状态
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingSaveResult: MethodChannel.Result? = null
    private var pendingSaveData: ByteArray? = null
    private var pendingScanResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getAppDataDir" -> result.success(filesDir.absolutePath)
                    "secureWrite" -> {
                        try {
                            val key = call.argument<String>("key")!!
                            val value = Base64.decode(call.argument<String>("value")!!, Base64.NO_WRAP)
                            secureWrite(key, value)
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("secure_write_failed", e.message, null)
                        }
                    }
                    "secureRead" -> {
                        try {
                            val key = call.argument<String>("key")!!
                            val value = secureRead(key)
                            result.success(
                                if (value == null) null
                                else Base64.encodeToString(value, Base64.NO_WRAP)
                            )
                        } catch (e: Exception) {
                            result.error("secure_read_failed", e.message, null)
                        }
                    }
                    "secureDelete" -> {
                        try {
                            val key = call.argument<String>("key")!!
                            secureDelete(key)
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("secure_delete_failed", e.message, null)
                        }
                    }
                    "authenticate" -> {
                        val reason = call.argument<String>("reason") ?: "解锁 Vaultly"
                        authenticate(reason, result)
                    }
                    "isBiometricAvailable" -> {
                        val bm = BiometricManager.from(this)
                        val can = if (Build.VERSION.SDK_INT >= 30) {
                            bm.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_WEAK)
                        } else {
                            @Suppress("DEPRECATION")
                            bm.canAuthenticate()
                        }
                        result.success(can == BiometricManager.BIOMETRIC_SUCCESS)
                    }
                    "pickFile" -> {
                        pendingPickResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            setType("*/*")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivityForResult(intent, REQUEST_PICK)
                    }
                    "saveFile" -> {
                        pendingSaveResult = result
                        pendingSaveData =
                            Base64.decode(call.argument<String>("data")!!, Base64.NO_WRAP)
                        val fileName = call.argument<String>("fileName") ?: "vaultly-export"
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            setType(call.argument<String>("mime") ?: "application/octet-stream")
                            putExtra(Intent.EXTRA_TITLE, fileName)
                            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                        }
                        startActivityForResult(intent, REQUEST_SAVE)
                    }
                    "shareFile" -> {
                        try {
                            val fileName = call.argument<String>("fileName")!!
                            val data =
                                Base64.decode(call.argument<String>("data")!!, Base64.NO_WRAP)
                            val mime = call.argument<String>("mime") ?: "application/octet-stream"
                            shareFile(fileName, data, mime)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("share_failed", e.message, null)
                        }
                    }
                    "scanQrCode" -> {
                        if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA)
                            == PackageManager.PERMISSION_GRANTED
                        ) {
                            pendingScanResult = result
                            launchScanner()
                        } else {
                            pendingScanResult = result
                            ActivityCompat.requestPermissions(
                                this, arrayOf(Manifest.permission.CAMERA), REQUEST_CAMERA
                            )
                        }
                    }
                    "openAppSettings" -> {
                        try {
                            startActivity(
                                Intent(
                                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.fromParts("package", packageName, null),
                                )
                            )
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    // ---- AndroidKeyStore 加密的本地安全存储 ----

    private fun getOrCreateKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(keystoreAlias, null) as? SecretKey)?.let { return it }
        val generator =
            KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                keystoreAlias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return generator.generateKey()
    }

    private fun secureStoreMap(): MutableMap<String, String> {
        val file = java.io.File(filesDir, secureFileName)
        val map = mutableMapOf<String, String>()
        if (file.exists()) {
            try {
                for (line in file.readText().lineSequence()) {
                    val idx = line.indexOf('=')
                    if (idx > 0) {
                        map[line.substring(0, idx)] = line.substring(idx + 1)
                    }
                }
            } catch (_: Exception) {
            }
        }
        return map
    }

    private fun persistSecureStore(map: Map<String, String>) {
        val file = java.io.File(filesDir, secureFileName)
        file.writeText(map.entries.joinToString("\n") { "${it.key}=${it.value}" })
    }

    private fun secureWrite(key: String, value: ByteArray) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        val iv = cipher.iv
        val encrypted = cipher.doFinal(value)
        val combined = ByteArray(iv.size + encrypted.size)
        iv.copyInto(combined)
        encrypted.copyInto(combined, iv.size)
        val map = secureStoreMap()
        map[key] = Base64.encodeToString(combined, Base64.NO_WRAP)
        persistSecureStore(map)
    }

    private fun secureRead(key: String): ByteArray? {
        val encoded = secureStoreMap()[key] ?: return null
        val combined = Base64.decode(encoded, Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.DECRYPT_MODE,
            getOrCreateKey(),
            GCMParameterSpec(128, combined, 0, 12),
        )
        return cipher.doFinal(combined, 12, combined.size - 12)
    }

    private fun secureDelete(key: String) {
        val map = secureStoreMap()
        map.remove(key)
        persistSecureStore(map)
    }

    // ---- 生物识别 ----

    private fun authenticate(reason: String, result: MethodChannel.Result) {
        val executor: Executor = ContextCompat.getMainExecutor(this)
        val prompt = BiometricPrompt(
            this,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(
                    authResult: BiometricPrompt.AuthenticationResult
                ) {
                    result.success(true)
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    result.success(false)
                }
            },
        )
        val promptInfo = BiometricPrompt.PromptInfo.Builder()
            .setTitle("Vaultly")
            .setSubtitle(reason)
            .setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_WEAK or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
            )
            .build()
        prompt.authenticate(promptInfo)
    }

    // ---- 文件选择 / 保存 / 分享 / 扫码 ----

    private fun launchScanner() {
        startActivityForResult(Intent(this, ScannerActivity::class.java), REQUEST_SCAN)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_CAMERA) {
            if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
                launchScanner()
            } else {
                val result = pendingScanResult
                pendingScanResult = null
                result?.error("camera_permission_denied", "相机权限被拒绝", null)
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            REQUEST_PICK -> {
                val result = pendingPickResult
                pendingPickResult = null
                if (resultCode != Activity.RESULT_OK || data?.data == null) {
                    result?.success(null)
                    return
                }
                val uri = data.data!!
                try {
                    contentResolver.takePersistableUriPermission(
                        uri, Intent.FLAG_GRANT_READ_URI_PERMISSION
                    )
                } catch (_: SecurityException) {
                }
                val bytes = readAllBytes(uri)
                val name = queryDisplayName(uri) ?: "picked.csv"
                val payload = mapOf(
                    "name" to name,
                    "data" to Base64.encodeToString(bytes, Base64.NO_WRAP),
                )
                result?.success(payload)
            }
            REQUEST_SAVE -> {
                val result = pendingSaveResult
                pendingSaveResult = null
                val bytes = pendingSaveData
                pendingSaveData = null
                if (resultCode != Activity.RESULT_OK || data?.data == null || bytes == null) {
                    result?.success(false)
                    return
                }
                try {
                    contentResolver.openOutputStream(data.data!!)?.use { it.write(bytes) }
                    result?.success(true)
                } catch (_: Exception) {
                    result?.success(false)
                }
            }
            REQUEST_SCAN -> {
                val result = pendingScanResult
                pendingScanResult = null
                if (data?.getBooleanExtra(ScannerActivity.EXTRA_FAILED, false) == true) {
                    result?.error(
                        "scan_failed",
                        data.getStringExtra(ScannerActivity.EXTRA_ERROR) ?: "扫码失败",
                        null,
                    )
                } else if (resultCode == Activity.RESULT_OK) {
                    result?.success(data?.getStringExtra(ScannerActivity.EXTRA_TEXT))
                } else {
                    // 用户取消：与 pickFile 语义对齐，返回 null
                    result?.success(null)
                }
            }
        }
    }

    private fun readAllBytes(uri: Uri): ByteArray {
        val output = ByteArrayOutputStream()
        contentResolver.openInputStream(uri)?.use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buffer)
                if (n <= 0) break
                output.write(buffer, 0, n)
            }
        }
        return output.toByteArray()
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                val idx = cursor.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
                if (idx >= 0 && cursor.moveToFirst()) cursor.getString(idx) else null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun shareFile(fileName: String, bytes: ByteArray, mime: String) {
        val dir = java.io.File(cacheDir, "share")
        if (!dir.exists()) dir.mkdirs()
        val file = java.io.File(dir, fileName)
        file.writeBytes(bytes)
        val uri = androidx.core.content.FileProvider.getUriForFile(
            this, "$packageName.fileprovider", file
        )
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = mime
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(Intent.createChooser(intent, "分享备份文件"))
    }

    companion object {
        private const val REQUEST_PICK = 4001
        private const val REQUEST_SAVE = 4002
        private const val REQUEST_CAMERA = 4003
        private const val REQUEST_SCAN = 4004
    }
}

/**
 * 全屏二维码扫描页（features/0004 / ADR 0008 方案 B）。
 *
 * CameraX（Preview + ImageAnalysis）取帧，ZXing core 解码 QR；
 * 识别成功回传文本并自动结束；关闭按钮 / 系统返回回传 null；
 * 相机初始化失败回传 EXTRA_FAILED，由 MainActivity 映射为 scan_failed。
 */
class ScannerActivity : ComponentActivity() {
    private var cameraProvider: ProcessCameraProvider? = null
    private val analyzerExecutor = Executors.newSingleThreadExecutor()
    private val handled = AtomicBoolean(false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val previewView = PreviewView(this)
        val overlay = ViewfinderOverlay(this)
        val density = resources.displayMetrics.density
        val root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        root.addView(
            previewView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            ),
        )
        root.addView(
            overlay,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            ),
        )
        val tip = TextView(this).apply {
            text = "将二维码对准取景框"
            textSize = 16f
            setTextColor(Color.WHITE)
            gravity = android.view.Gravity.CENTER
        }
        root.addView(
            tip,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL,
            ).apply { bottomMargin = (96 * density).toInt() },
        )
        val closeButton = TextView(this).apply {
            text = "✕ 关闭"
            textSize = 16f
            setTextColor(Color.WHITE)
            contentDescription = "关闭扫描页"
            val pad = (12 * density).toInt()
            setPadding(pad, pad, pad, pad)
            setOnClickListener { finish() }
        }
        root.addView(
            closeButton,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP or Gravity.START,
            ),
        )
        setContentView(root)
        bindCamera(previewView)
    }

    private fun bindCamera(previewView: PreviewView) {
        val future = ProcessCameraProvider.getInstance(this)
        future.addListener(
            {
                try {
                    val provider = future.get()
                    cameraProvider = provider
                    val preview = Preview.Builder().build().also {
                        it.setSurfaceProvider(previewView.surfaceProvider)
                    }
                    val analysis = ImageAnalysis.Builder()
                        .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                        .build()
                        .also {
                            it.setAnalyzer(
                                analyzerExecutor,
                                QrAnalyzer { text -> onQrDetected(text) },
                            )
                        }
                    provider.unbindAll()
                    provider.bindToLifecycle(
                        this, CameraSelector.DEFAULT_BACK_CAMERA, preview, analysis
                    )
                } catch (_: Exception) {
                    failAndFinish("相机初始化失败")
                }
            },
            ContextCompat.getMainExecutor(this),
        )
    }

    /** 识别成功：仅处理一次，回传文本后自动结束扫描页。 */
    private fun onQrDetected(text: String) {
        if (!handled.compareAndSet(false, true)) return
        runOnUiThread {
            setResult(Activity.RESULT_OK, Intent().putExtra(EXTRA_TEXT, text))
            finish()
        }
    }

    private fun failAndFinish(message: String) {
        if (!handled.compareAndSet(false, true)) return
        runOnUiThread {
            val intent = Intent()
                .putExtra(EXTRA_FAILED, true)
                .putExtra(EXTRA_ERROR, message)
            setResult(Activity.RESULT_OK, intent)
            finish()
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        try {
            cameraProvider?.unbindAll()
        } catch (_: Exception) {
        }
        analyzerExecutor.shutdown()
    }

    companion object {
        const val EXTRA_TEXT = "text"
        const val EXTRA_FAILED = "failed"
        const val EXTRA_ERROR = "error"
    }
}

/** 取景框遮罩：四周半透明黑色，中间透出预览并描白色圆角框（视觉细节为实现期小决策，ADR 0008）。 */
private class ViewfinderOverlay(context: Context) : View(context) {
    private val density = resources.displayMetrics.density
    private val maskPaint = Paint().apply { color = 0x99000000.toInt() }
    private val framePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 3f * density
        color = Color.WHITE
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val side = (minOf(width, height) * 0.66f).toInt()
        val rect = RectF(
            (width - side) / 2f,
            (height - side) / 2f,
            (width + side) / 2f,
            (height + side) / 2f,
        )
        canvas.save()
        canvas.clipOutRect(rect)
        canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), maskPaint)
        canvas.restore()
        canvas.drawRoundRect(rect, 16f * density, 16f * density, framePaint)
    }
}

/** ZXing QR 逐帧解码分析器：Y 平面 → 亮度图 → 解码。 */
private class QrAnalyzer(private val onDetected: (String) -> Unit) : ImageAnalysis.Analyzer {
    private val reader = QRCodeReader()
    private val hints = mapOf(
        DecodeHintType.TRY_HARDER to true,
        DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE),
    )

    override fun analyze(image: ImageProxy) {
        try {
            // 不做额外旋转：QR 解码由三个 finder pattern 定位，方向无关，
            // 任意取景角度均可识别（仅需 QR，无 1D 条码的行扫描方向问题）。
            val source = luminanceSource(image)
            val text = try {
                reader.decode(BinaryBitmap(HybridBinarizer(source)), hints).text
            } catch (_: ReaderException) {
                null
            } finally {
                reader.reset()
            }
            if (!text.isNullOrEmpty()) {
                onDetected(text)
            }
        } finally {
            image.close()
        }
    }

    private fun luminanceSource(image: ImageProxy): PlanarYUVLuminanceSource {
        val width = image.width
        val height = image.height
        val plane = image.planes[0]
        val buffer = plane.buffer
        val rowStride = plane.rowStride
        val data: ByteArray
        if (rowStride == width) {
            data = ByteArray(buffer.remaining())
            buffer.get(data)
        } else {
            // Y 平面行 stride 常因对齐大于 width，需逐行拷贝去掉填充
            data = ByteArray(width * height)
            var out = 0
            for (row in 0 until height) {
                buffer.position(row * rowStride)
                for (col in 0 until width) {
                    data[out++] = buffer.get()
                }
            }
        }
        return PlanarYUVLuminanceSource(data, width, height, 0, 0, width, height, false)
    }
}
