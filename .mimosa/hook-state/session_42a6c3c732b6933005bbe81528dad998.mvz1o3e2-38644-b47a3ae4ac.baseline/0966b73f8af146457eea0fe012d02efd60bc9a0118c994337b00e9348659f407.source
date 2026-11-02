package com.vaultly.app

import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.BitMatrix
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import com.google.zxing.qrcode.QRCodeWriter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 扫码解码链路单测（features/0004）：
 * 用 ZXing 生成真实二维码位图，转成与 CameraX Y 平面一致的亮度字节数组，
 * 再走 [QrAnalyzer] 相同的解码步骤（PlanarYUVLuminanceSource + HybridBinarizer
 * + QRCodeReader + hints）验证识别正确性。
 *
 * 相机取帧 / 预览 / 权限等设备行为不在 JVM 单测范围，已在模拟器实测验证。
 */
class QrDecodeTest {
    private val hints = mapOf(
        DecodeHintType.TRY_HARDER to true,
        DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE),
    )

    /** BitMatrix → 亮度字节数组（黑 = 0x00，白 = 0xFF），即 Y 平面语义。 */
    private fun toLuminance(matrix: BitMatrix): Luma {
        val w = matrix.width
        val h = matrix.height
        val data = ByteArray(w * h)
        for (y in 0 until h) {
            for (x in 0 until w) {
                data[y * w + x] = if (matrix.get(x, y)) 0 else 0xFF.toByte()
            }
        }
        return Luma(data, w, h)
    }

    private fun decode(luma: Luma): String? {
        val source = PlanarYUVLuminanceSource(
            luma.data, luma.width, luma.height, 0, 0, luma.width, luma.height, false
        )
        val reader = QRCodeReader()
        return try {
            reader.decode(BinaryBitmap(HybridBinarizer(source)), hints).text
        } catch (_: ReaderException) {
            null
        } finally {
            reader.reset()
        }
    }

    /** 逆时针旋转亮度数据（新宽 = 旧高），用于验证解码对取景方向不敏感。 */
    private fun rotateCounterClockwise(luma: Luma): Luma {
        val out = ByteArray(luma.data.size)
        for (y in 0 until luma.height) {
            for (x in 0 until luma.width) {
                out[(luma.width - 1 - x) * luma.height + y] = luma.data[y * luma.width + x]
            }
        }
        return Luma(out, luma.height, luma.width)
    }

    @Test
    fun `otpauth 链接二维码可解码出原文`() {
        val text = "otpauth://totp/GitHub:me?secret=JBSWY3DPEHPK3PXP&issuer=GitHub"
        val luma = toLuminance(QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 240, 240))
        assertEquals(text, decode(luma))
    }

    @Test
    fun `裸 Base32 密钥二维码可解码出原文`() {
        val text = "JBSWY3DPEHPK3PXP"
        val luma = toLuminance(QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 240, 240))
        assertEquals(text, decode(luma))
    }

    @Test
    fun `旋转 90 度后仍可解码（QR 对取景方向不敏感）`() {
        val text = "otpauth://totp/GitHub:me?secret=JBSWY3DPEHPK3PXP&issuer=GitHub"
        val luma = toLuminance(QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 240, 240))
        assertEquals(text, decode(rotateCounterClockwise(luma)))
    }

    @Test
    fun `非二维码画面解码失败返回 null 不抛出（对应 QrAnalyzer 跳帧路径）`() {
        // 随机噪声亮度图：应稳定走 ReaderException → null
        val w = 240
        val h = 240
        val data = ByteArray(w * h) { i -> ((i * 31 + 7) % 256).toByte() }
        assertTrue(decode(Luma(data, w, h)) == null)
    }

    private data class Luma(val data: ByteArray, val width: Int, val height: Int)
}
