package app.livecaster.scene

import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCodec
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import org.junit.Test

class InsetFramingTest {
    private val both = Orientation.entries

    private fun scene(orientation: Orientation) =
        Scene("s", "場面", orientation, layers = listOf(Layer.Camera(id = "camera"))).withPip(true)

    private fun Frame.isInside() = x >= -0.001f && y >= -0.001f && x + width <= 1.001f && y + height <= 1.001f

    @Test
    fun aNewPipIsTallAndEveryShapeIsRecognizedAgain() {
        for (orientation in both) {
            val pip = scene(orientation).pip!!
            assertEquals(PipShape.TALL, pip.shape(orientation))
            for (shape in PipShape.entries) {
                val shaped = pip.shaped(shape, orientation)
                assertEquals(shape, shaped.shape(orientation), "$orientation")
                assertTrue(shaped.frame.isInside(), "$orientation $shape ${shaped.frame}")
                // 保存の決まり（角の丸みは0〜1など）に収まる。
                SceneCodec.validate(scene(orientation).changePip { it.shaped(shape, orientation) })
            }
        }
    }

    @Test
    fun resizingKeepsTheShapeAndTheLimits() {
        for (orientation in both) {
            val frame = scene(orientation).pip!!.frame
            for (width in listOf(0.01f, 0.15f, 0.4f, 5f)) {
                val sized = frame.pipSized(width, orientation)
                assertTrue(sized.width in 0.14f..0.61f && sized.height <= 0.81f && sized.isInside(), "$orientation $width $sized")
                assertEquals(frame.width / frame.height, sized.width / sized.height, 0.01f)
            }
        }
    }

    @Test
    fun movingStaysInsideAndSnapsToTheEdgeLine() {
        val frame = Frame(0.4f, 0.4f, 0.3f, 0.225f)
        val corner = frame.pipMoved(9f, 9f)
        assertTrue(corner.isInside())
        val snapped = corner.pipSnapped(Orientation.PORTRAIT)
        // 画面の上で見た、右と下の空きが同じ。
        assertEquals(PIP_MARGIN, 1 - snapped.x - snapped.width, 0.001f)
        assertEquals(PIP_MARGIN * 9 / 16, 1 - snapped.y - snapped.height, 0.001f)
        assertEquals(frame, frame.pipSnapped(Orientation.PORTRAIT))
        assertEquals(PIP_MARGIN, frame.pipMoved(-9f, 0f).pipSnapped(Orientation.PORTRAIT).x)
    }

    @Test
    fun aLockedPipDoesNotMove() {
        val locked = scene(Orientation.PORTRAIT).let { s -> s.copy(layers = s.layers.map { if (it is Layer.CameraPip) it.copy(locked = true) else it }) }
        assertEquals(locked, locked.changePip { it.copy(frame = Frame(0f, 0f, 0.2f, 0.2f)) })
    }
}
