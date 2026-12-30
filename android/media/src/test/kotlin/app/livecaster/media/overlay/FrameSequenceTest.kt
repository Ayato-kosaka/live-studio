package app.livecaster.media.overlay

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.GraphicsMode
import java.io.File
import kotlin.math.abs
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 動く画像を1コマずつ、別の復号（Pillow）で戻した絵と比べる。`名前.png` は、全部のコマを縦に並べたもの。 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class FrameSequenceTest {
    @get:Rule
    val folder = TemporaryFolder()

    private fun bytes(name: String) = checkNotNull(javaClass.getResourceAsStream("/animated/$name")).use { it.readBytes() }

    private fun file(name: String, data: ByteArray = bytes(name)): File = folder.root.resolve(name).also { it.writeBytes(data) }

    private fun check(name: String, delays: List<Int>) {
        val sequence = assertNotNull(FrameSequence.open(file(name)), name)
        val strip = bytes("$name.png").let { BitmapFactory.decodeByteArray(it, 0, it.size) }
        val (w, h) = sequence.width to sequence.height
        assertEquals(strip.width to strip.height, w to h * sequence.frameCount, name)
        val canvas = IntArray(w * h)
        val expected = IntArray(w * h)
        // 2周する。終わりから頭に戻るところで、前の絵が残らないことも見る。
        repeat(2) { lap ->
            for (i in 0 until sequence.frameCount) {
                assertEquals(delays[i], sequence.next(canvas), "$name の ${i}コマ目の長さ")
                strip.getPixels(expected, 0, w, 0, i * h, w, h)
                val wrong = canvas.indices.count { !near(expected[it], canvas[it]) }
                assertEquals(0, wrong, "$name の ${lap + 1}周目 ${i}コマ目")
            }
        }
    }

    private fun near(a: Int, b: Int): Boolean {
        if (a ushr 24 == 0 && b ushr 24 == 0) return true
        return listOf(0, 8, 16, 24).all { abs(((a ushr it) and 0xff) - ((b ushr it) and 0xff)) <= 2 }
    }

    @Test
    fun GIFはどの片づけ方でも全部のコマが元の絵になる() {
        check("clear.gif", listOf(40, 120, 100, 200, 70, 90))
        check("previous.gif", List(6) { 80 })
        check("keep.gif", List(6) { 50 })
        check("diff.gif", List(6) { 100 })
    }

    @Test
    fun WebPも全部のコマが元の絵になる() {
        check("clear.webp", listOf(40, 120, 60, 200, 70, 90))
        check("keep.webp", List(6) { 50 })
    }

    @Test
    fun 中の絵が入れ物の言う大きさと違うWebPは_そのコマを描かない() {
        val lying = bytes("keep.webp")
        val frame = "ANMF".toByteArray()
        var found = 0
        for (at in 0 until lying.size - 20) if (frame.indices.all { lying[at + it] == frame[it] }) {
            // 名前4・長さ4・横位置3・縦位置3 のあとが、幅引く1。
            lying[at + 14] = (lying[at + 14] - 2).toByte()
            found++
        }
        assertTrue(found > 1)
        val sequence = assertNotNull(FrameSequence.open(file("lying.webp", lying)))
        val canvas = IntArray(sequence.width * sequence.height)
        repeat(sequence.frameCount) {
            sequence.next(canvas)
            assertTrue(canvas.all { it == 0 })
        }
    }

    @Test
    fun 壊れた絵と動かない絵は動かさず落ちもしない() {
        for (name in listOf("clear.gif", "diff.gif", "clear.webp", "keep.webp")) {
            val whole = bytes(name)
            for (cut in 0 until whole.size step 7) {
                val sequence = FrameSequence.open(file("cut-$name", whole.copyOf(cut))) ?: continue
                val player = AnimationPlayer(sequence)
                repeat(20) { player.step() }
            }
        }
        val still = folder.root.resolve("still.png")
        Bitmap.createBitmap(8, 8, Bitmap.Config.ARGB_8888).let { b -> still.outputStream().use { b.compress(Bitmap.CompressFormat.PNG, 100, it) } }
        assertNull(FrameSequence.open(still))
        assertNull(FrameSequence.open(folder.root.resolve("none.gif")))
    }

    @Test
    fun 細かい動きは毎秒15回までにまとめる() {
        val player = AnimationPlayer(assertNotNull(FrameSequence.open(file("keep.gif"))))
        repeat(12) { assertTrue(assertNotNull(player.step()).delayMs >= 1_000 / AnimationPlayer.MAX_FPS) }
    }
}
