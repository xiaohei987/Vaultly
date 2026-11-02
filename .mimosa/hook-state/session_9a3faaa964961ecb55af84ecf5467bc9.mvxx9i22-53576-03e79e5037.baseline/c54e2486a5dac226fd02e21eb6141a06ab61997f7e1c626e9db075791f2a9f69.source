package com.vaultly.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.annotation.NonNull
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.security.KeyStore
import java.util.concurrent.Executor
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
 */
class MainActivity : FlutterFragmentActivity() {
    private val channelName = "vaultly/platform"
    private val keystoreAlias = "vaultly_rk_wrapping"
    private val secureFileName = "secure_store.bin"

    // SAF 回调间共享状态
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingSaveResult: MethodChannel.Result? = null
    private var pendingSaveData: ByteArray? = null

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

    // ---- 文件选择 / 保存 / 分享 ----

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
    }
}
