package app.livecaster.media.camera

import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Scene
import app.livecaster.media.CameraControls
import app.livecaster.media.ManualExposureRange
import org.junit.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class CameraChoicesTest {
    private val both = CameraFacing.entries.toSet()
    private val pip = Layer.CameraPip("p", Frame(0.6f, 0.6f, 0.3f, 0.3f))

    private fun scene(vararg layers: Layer) = Scene("s", "s", layers = layers.toList())

    @Test
    fun 小窓は主と反対のカメラを映す() {
        val s = scene(Layer.Camera("c"), pip)
        assertEquals(CameraPlan(CameraFacing.BACK, CameraFacing.FRONT), CameraPlan.of(s, both))
        val swapped = scene(Layer.Camera("c", facing = CameraFacing.FRONT), pip)
        assertEquals(CameraPlan(CameraFacing.FRONT, CameraFacing.BACK), CameraPlan.of(swapped, both))
    }

    @Test
    fun 映さないカメラは開かない() {
        assertEquals(CameraPlan(null, null), CameraPlan.of(scene(Layer.Text("t", Frame.FULL, text = "休憩中")), both))
        assertEquals(CameraPlan(null, null), CameraPlan.of(scene(Layer.Camera("c", visible = false)), both))
        assertEquals(
            CameraPlan(CameraFacing.BACK, null),
            CameraPlan.of(scene(Layer.Camera("c"), pip.copy(visible = false)), both),
        )
    }

    @Test
    fun 頼まれた向きのカメラが無ければある方を使う() {
        val s = scene(Layer.Camera("c", facing = CameraFacing.BACK), pip)
        assertEquals(CameraPlan(CameraFacing.FRONT, null), CameraPlan.of(s, setOf(CameraFacing.FRONT)))
        assertEquals(CameraPlan(null, null), CameraPlan.of(s, emptySet()))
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

    @Test
    fun 触った点をセンサーの向きの四角に直す() {
        val area = intArrayOf(0, 0, 4_000, 3_000)
        fun center(orientation: Int, mirrored: Boolean, x: Float, y: Float): Pair<Int, Int> {
            val (l, t, r, b) = CameraChoices.meteringArea(area, 16f / 9, orientation, mirrored, x, y)
            assertTrue(l >= 0 && t >= 0 && r <= 4_000 && b <= 3_000 && l < r && t < b)
            return (l + r) / 2 to (t + b) / 2
        }
        assertEquals(2_000 to 1_500, center(90, false, 0.5f, 0.5f))
        // 後ろのカメラ（90度）。立てた画の上の真ん中は、センサーの左の真ん中。
        assertEquals(1_000 to 1_500, center(90, false, 0.5f, 0.25f))
        // 画の右寄りは、センサーの上寄り。16:9 の絵は、上下が 375 ずつ切られている。
        assertEquals(2_000 to 375 + 562, center(90, false, 0.75f, 0.5f))
        // 前のカメラ（270度・鏡）。画の上の真ん中は、センサーの右の真ん中。
        assertEquals(3_000 to 1_500, center(270, true, 0.5f, 0.25f))
        assertEquals(2_000 to 375 + 562, center(270, true, 0.75f, 0.5f))
        // 端を触っても、はみ出さない。
        center(90, false, 0f, 0f)
        center(270, true, 1f, 1f)
    }

    @Test
    fun ISOとシャッターは片方だけ決めても暗転しない() {
        fun manual(controls: CameraControls, range: ManualExposureRange? = manualRange, auto: Exposure? = Exposure(400, 8_000_000)) =
            Exposure.manual(controls, range, auto, fps = 30)
        assertEquals(null, manual(CameraControls()))
        assertEquals(null, manual(CameraControls(iso = 100), range = null))
        assertEquals(Exposure(800, 8_000_000), manual(CameraControls(iso = 800)))
        assertEquals(Exposure(400, 2_000_000), manual(CameraControls(shutterNs = 2_000_000)))
        // 1コマより長いシャッターは使わない。範囲の外の ISO は収める。
        assertEquals(Exposure(3_200, 1_000_000_000L / 30), manual(CameraControls(iso = 99_999, shutterNs = 400_000_000)))
        assertTrue(checkNotNull(manual(CameraControls(iso = 100), auto = null)).shutterNs in 1_000_000..33_333_333)
    }

    private val manualRange = ManualExposureRange(iso = 50..3_200, shutterNs = 10_000L..500_000_000L)
}
