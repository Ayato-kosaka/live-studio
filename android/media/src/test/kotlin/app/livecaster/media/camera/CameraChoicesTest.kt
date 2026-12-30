package app.livecaster.media.camera

import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Scene
import org.junit.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals

class CameraChoicesTest {
    private val both = CameraFacing.entries.toSet()
    private val pip = Layer.CameraPip("p", Frame(0.6f, 0.6f, 0.3f, 0.3f))

    private fun scene(vararg layers: Layer) = Scene("s", "s", layers = layers.toList())

    @Test
    fun 前後同時は対応した端末だけで開く() {
        val s = scene(Layer.Camera("c"), pip)
        assertEquals(CameraPlan(CameraFacing.BACK, CameraFacing.FRONT), CameraPlan.of(s, both, together = true))
        assertEquals(CameraPlan(CameraFacing.BACK, null), CameraPlan.of(s, both, together = false))
    }

    @Test
    fun 映さないカメラは開かない() {
        assertEquals(CameraPlan(null, null), CameraPlan.of(scene(Layer.Text("t", Frame.FULL, text = "休憩中")), both, true))
        assertEquals(CameraPlan(null, null), CameraPlan.of(scene(Layer.Camera("c", visible = false)), both, true))
        assertEquals(
            CameraPlan(CameraFacing.BACK, null),
            CameraPlan.of(scene(Layer.Camera("c"), pip.copy(visible = false)), both, true),
        )
    }

    @Test
    fun 頼まれた向きのカメラが無ければある方を使う() {
        val s = scene(Layer.Camera("c", facing = CameraFacing.BACK), pip)
        assertEquals(CameraPlan(CameraFacing.FRONT, null), CameraPlan.of(s, setOf(CameraFacing.FRONT), true))
        assertEquals(CameraPlan(null, null), CameraPlan.of(s, emptySet(), true))
    }

    @Test
    fun 絵の大きさは足りるうちでいちばん小さい16対9にする() {
        val sizes = listOf(
            PixelSize(4000, 3000), PixelSize(3840, 2160), PixelSize(1920, 1440), PixelSize(1920, 1080),
            PixelSize(1280, 720), PixelSize(720, 480), PixelSize(640, 480),
        )
        assertEquals(PixelSize(1920, 1080), CameraChoices.size(sizes, 1080))
        assertEquals(PixelSize(1280, 720), CameraChoices.size(sizes, 720))
        assertEquals(PixelSize(1280, 720), CameraChoices.size(sizes, 480))
        assertEquals(PixelSize(1920, 1080), CameraChoices.size(listOf(PixelSize(1920, 1080), PixelSize(4000, 3000)), 2160))
        assertEquals(PixelSize(640, 480), CameraChoices.size(listOf(PixelSize(640, 480), PixelSize(2592, 1944)), 480))
    }

    @Test
    fun コマ数は使う分だけ撮る固定を選ぶ() {
        val ranges = listOf(FpsRange(15, 15), FpsRange(7, 30), FpsRange(24, 24), FpsRange(30, 30), FpsRange(60, 60))
        assertEquals(FpsRange(30, 30), CameraChoices.fps(ranges, 30))
        assertEquals(FpsRange(24, 24), CameraChoices.fps(ranges, 24))
        assertEquals(FpsRange(15, 15), CameraChoices.fps(ranges, 15))
        assertEquals(FpsRange(15, 30), CameraChoices.fps(listOf(FpsRange(7, 30), FpsRange(15, 30), FpsRange(60, 60)), 24))
        assertEquals(FpsRange(15, 30), CameraChoices.fps(listOf(FpsRange(7, 24), FpsRange(15, 30)), 60))
    }

    @Test
    fun 倍率は真ん中を軸に切り出す() {
        assertContentEquals(intArrayOf(0, 0, 4000, 3000), CameraChoices.cropForZoom(4000, 3000, 1f))
        assertContentEquals(intArrayOf(1000, 750, 3000, 2250), CameraChoices.cropForZoom(4000, 3000, 2f))
    }
}
