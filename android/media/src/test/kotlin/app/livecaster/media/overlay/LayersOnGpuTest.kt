package app.livecaster.media.overlay

import android.graphics.Bitmap
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.OverlayContent
import app.livecaster.core.scene.ReactionKind
import app.livecaster.core.scene.Stroke
import app.livecaster.core.scene.TextMotion
import app.livecaster.media.gl.Compositor
import app.livecaster.media.gl.ContentRect
import app.livecaster.media.gl.DrawItem
import app.livecaster.media.gl.Geometry
import app.livecaster.media.gl.JvmGl
import app.livecaster.media.gl.Picture
import com.google.zxing.BinaryBitmap
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.GraphicsMode
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 貼り付けを、絵にするところから GPU（Mesa）で重ねるところまで通し、出来上がりの画で確かめる。 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LayersOnGpuTest {
    private lateinit var gl: JvmGl
    private lateinit var compositor: Compositor
    private val design = DesignCanvas(landscape = false)
    private val painter = ArtworkPainter({ null }, design.shortSide)

    @Before
    fun open() {
        gl = JvmGl.openOrSkip()
        compositor = Compositor(gl)
    }

    @After
    fun close() {
        if (!::gl.isInitialized) return
        compositor.close()
        gl.close()
    }

    private fun upload(bitmap: Bitmap) = gl.textureOf(bitmap.width, bitmap.height) { x, y -> bitmap.getPixel(x, y).toLong() and 0xFFFFFFFF }

    private fun content(painted: PaintedArtwork, frame: Frame) = painted.content
        ?: ContentRect.fitInside(painted.bitmap.width, painted.bitmap.height, frame, design.width, design.height)

    private fun item(layer: Layer, content: OverlayContent = OverlayContent()): DrawItem.Picture? {
        val artwork = OverlayPlanner.artwork(layer, content, { "" }, design) ?: return null
        val painted = painter.paint(artwork) ?: return null
        return DrawItem.Picture(upload(painted.bitmap), false, Geometry.FLIP_Y, layer.frame, layer.opacity, content(painted, layer.frame))
    }

    private fun draw(vararg items: DrawItem, width: Int = design.width, height: Int = design.height): Picture {
        val gray = gl.textureOf(2, 2) { _, _ -> 0xFF808080 }
        val background = DrawItem.Picture(gray, false, Geometry.FLIP_Y, Frame.FULL, 1f)
        val target = gl.createTarget(width, height)
        compositor.draw(listOf(background) + items, null, target, width, height)
        return gl.read(target).also { gl.deleteTarget(target) }
    }

    private fun Picture.isBackground(x: Int, y: Int) = at(x, y).take(3).all { it in 126..130 }

    private fun readQr(p: Picture): String {
        val pixels = IntArray(p.width * p.height) { i -> p.at(i % p.width, i / p.width).let { (it[0] shl 16) or (it[1] shl 8) or it[2] } }
        return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(RGBLuminanceSource(p.width, p.height, pixels)))).text
    }

    @Test
    fun QRは画面の4分の1の幅でも_下げた解像度でも読める() {
        val url = "https://www.example.com/watch?v=abcdefghijk&t=100"
        val layer = Layer.Qr("q", Frame(0.7f, 0.75f, 0.26f, 0.2f), content = url)
        val item = assertNotNull(item(layer))
        assertEquals(url, readQr(draw(item)))
        assertEquals(url, readQr(draw(item, width = 720, height = 1_280)))
        assertEquals(url, readQr(draw(item, width = 480, height = 848)))
    }

    @Test
    fun 描いた線は描いた場所に_描いた色で出る() {
        val strokes = listOf(
            Stroke(listOf(0.1f, 0.5f, 0.3f, 0.5f, 0.5f, 0.5f), "#FFFF0000", 0.02f),
            Stroke(listOf(0.8f, 0.2f), "#FF00FF00", 0.05f),
            Stroke(listOf(0.8f, 0.2f, 0.8f, 0.2f), "#FF00FF00", 0.05f),
        )
        val p = draw(assertNotNull(item(Layer.Drawing("d", strokes = strokes))))
        assertTrue(p.at(300, 960).let { it[0] > 250 && it[1] < 5 })
        assertTrue(p.at(864, 384).let { it[1] > 250 && it[0] < 5 })
        assertTrue(p.isBackground(700, 960) && p.isBackground(300, 1_000) && p.isBackground(864, 450))
        assertNull(item(Layer.Drawing("d")))
    }

    @Test
    fun 流す文字は枠の中だけに出て左へ動く() {
        val layer = Layer.Text("t", Frame(0.2f, 0.4f, 0.6f, 0.1f), text = "■".repeat(40), motion = TextMotion.SCROLL)
        val painted = assertNotNull(painter.paint(assertNotNull(OverlayPlanner.artwork(layer, OverlayContent(), { "" }, design))))
        assertTrue(painted.bitmap.width > design.width, "1行のまま: ${painted.bitmap.width}")
        val texture = upload(painted.bitmap)
        fun at(ms: Long): Picture {
            val look = assertNotNull(TextMotions.look(layer.motion, layer.frame, content(painted, layer.frame), 0.3f, ms))
            return draw(DrawItem.Picture(texture, false, look.textureMatrix, look.frame, look.opacity, look.content))
        }
        fun Picture.left() = (0 until width).firstOrNull { x -> (780 until 940).any { !isBackground(x, it) } }
        val early = at(1_000)
        val later = at(2_000)
        assertTrue(assertNotNull(later.left()) < assertNotNull(early.left()) - 100)
        val full = at(6_000)
        for (y in 760 until 970 step 3) {
            assertTrue(full.isBackground(210, y) && full.isBackground(870, y), "枠の外にはみ出している")
        }
        assertTrue((230 until 850 step 5).count { x -> !full.isBackground(x, 864) } > 60)
        // 熱で止めているあいだは、折り返して全部を見せる。
        val still = OverlayPlanner.artwork(layer, OverlayContent(), { "" }, design, moving = false) as Artwork.Text
        assertTrue(!still.singleLine)
    }

    @Test
    fun 絵文字は全種類が絵になる() {
        for (kind in ReactionKind.entries) {
            val bitmap = assertNotNull(painter.paint(Artwork.Emoji(ReactionStage.emoji(kind)))).bitmap
            val pixels = IntArray(bitmap.width * bitmap.height).also { bitmap.getPixels(it, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height) }
            assertTrue(pixels.count { it ushr 24 > 128 } > pixels.size / 20, "$kind")
        }
    }
}
