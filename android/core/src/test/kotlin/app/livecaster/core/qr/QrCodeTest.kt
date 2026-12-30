package app.livecaster.core.qr

import com.google.zxing.common.BitMatrix
import com.google.zxing.qrcode.decoder.Decoder
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

/** 自分で書いた QR を、別の読み取り（ZXing）で読む。 */
class QrCodeTest {
    private fun read(code: QrCode) = Decoder().decode(
        BitMatrix(code.size).also { m -> for (y in 0 until code.size) for (x in 0 until code.size) if (code[x, y]) m.set(x, y) },
    )

    @Test
    fun どの長さでも訂正に頼らずそのまま読める() {
        val random = Random(24)
        val sizes = HashSet<Int>()
        for (length in 1..QrCode.MAX_BYTES) {
            val text = String(CharArray(length) { random.nextInt(0x21, 0x7f).toChar() })
            val code = QrCode.of(text)
            val result = read(code)
            assertEquals(text, result.text, "$length バイト")
            assertEquals(0, result.errorsCorrected, "$length バイトで誤りがある")
            assertTrue(result.ecLevel in setOf("M", "Q", "H"), "訂正が弱い: ${result.ecLevel}")
            sizes += code.size
        }
        // 版 1〜17 の全部（表の全部の行）を通った。
        assertEquals((1..17).map { it * 4 + 17 }.toSet(), sizes)
    }

    @Test
    fun URLと日本語を読める() {
        for (text in listOf("https://example.com/live?ref=配信", "今日のお店はこちら🍜", "A")) assertEquals(text, read(QrCode.of(text)).text)
        assertEquals(ErrorCorrectionLevel.H.name, read(QrCode.of("A")).ecLevel)
    }

    @Test
    fun 入らないものは作らない() {
        assertFailsWith<IllegalArgumentException> { QrCode.of("") }
        assertFailsWith<IllegalArgumentException> { QrCode.of("あ".repeat(QrCode.MAX_BYTES / 3 + 1)) }
    }
}
