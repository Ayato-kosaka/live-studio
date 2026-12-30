package app.livecaster.media.gl

import app.livecaster.core.control.BeautyCap
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.Frame
import org.junit.Test
import kotlin.math.abs
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class GeometryTest {
    private fun assertPoint(expected: Pair<Float, Float>, actual: Pair<Float, Float>) = assertTrue(
        abs(expected.first - actual.first) < 1e-4 && abs(expected.second - actual.second) < 1e-4,
        "$expected と $actual",
    )

    @Test
    fun 枠の割合がそのまま画面の位置になる() {
        val m = Geometry.placement(Frame(0.25f, 0.1f, 0.5f, 0.2f), 1080, 1920)
        assertPoint(-0.5f to 0.8f, Geometry.map(m, 0f, 1f)) // 左上
        assertPoint(0.5f to 0.4f, Geometry.map(m, 1f, 0f)) // 右下
    }

    @Test
    fun 解像度を落としても見た目の位置は変わらない() {
        val frame = Frame(0.3f, 0.6f, 0.4f, 0.1f, rotationDeg = 33f)
        val large = Geometry.placement(frame, 1080, 1920)
        val small = Geometry.placement(frame, 720, 1280)
        for ((x, y) in listOf(0f to 0f, 1f to 0f, 0f to 1f, 1f to 1f)) {
            assertPoint(Geometry.map(large, x, y), Geometry.map(small, x, y))
        }
    }

    @Test
    fun 画像は縦横比を保って枠の真ん中に収まる() {
        assertEquals(ContentRect(0f, 0.25f, 1f, 0.5f), ContentRect.fitInside(200, 100, Frame(0f, 0f, 0.5f, 0.5f), 200, 200))
        assertEquals(ContentRect(0.25f, 0f, 0.5f, 1f), ContentRect.fitInside(100, 200, Frame(0f, 0f, 0.5f, 0.5f), 200, 200))
    }

    @Test
    fun 外の映像は縦横比を保って収め_中心と回転を変えない() {
        // 1080×1920 の画面いっぱいに横長（16:9）の映像。上下が空く。
        val fitted = ContentRect.fittedFrame(1_920, 1_080, Frame(0f, 0f, 1f, 1f, 30f), 1_080, 1_920)
        assertEquals(1f, fitted.width)
        assertEquals(1_080f * 9 / 16 / 1_920, fitted.height, 1e-5f)
        assertEquals(0.5f, fitted.y + fitted.height / 2, 1e-5f)
        assertEquals(30f, fitted.rotationDeg)
    }

    @Test
    fun 向きは画面だけが回っても配信の途中で変わらない() {
        assertEquals(0, OutputRotation.resolve(landscape = false, naturalLandscape = false, displayRotation = 0, previous = null))
        assertEquals(270, OutputRotation.resolve(landscape = true, naturalLandscape = false, displayRotation = 270, previous = 90))
        assertEquals(270, OutputRotation.resolve(landscape = true, naturalLandscape = false, displayRotation = 0, previous = 270))
        assertEquals(90, OutputRotation.resolve(landscape = true, naturalLandscape = false, displayRotation = 0, previous = null))
        // 横が自然な向きのタブレット。
        assertEquals(0, OutputRotation.resolve(landscape = true, naturalLandscape = true, displayRotation = 0, previous = null))
    }

    @Test
    fun 何もしない効果は計算を持たない() {
        assertNull(ColorAdjust.of(EffectSettings()))
        assertNull(ColorAdjust.of(EffectSettings(smoothing = 1f)))
        assertNull(BeautyPlan.of(BeautyPlan.targetStrength(0f, BeautyCap.FULL), BeautyCap.FULL))
        assertNull(BeautyPlan.of(BeautyPlan.targetStrength(1f, BeautyCap.OFF), BeautyCap.OFF))
    }

    @Test
    fun どのつまみの端でも白と黒の順番が逆にならない() {
        for (b in listOf(-1f, 1f)) for (c in listOf(-1f, 1f)) {
            val adjust = checkNotNull(ColorAdjust.of(EffectSettings(brightness = b, contrast = c)))
            val ramp = (0..20).map { adjust.apply(it / 20f, it / 20f, it / 20f)[0] }
            assertTrue(ramp.zipWithNext().all { (a, z) -> z >= a - 1e-6 }, "明るさ $b・コントラスト $c: $ramp")
        }
    }

    @Test
    fun 熱の上限が下がると美肌は弱く軽くなり一瞬では変わらない() {
        assertEquals(0.6f, BeautyPlan.targetStrength(1f, BeautyCap.LIGHT))
        val full = checkNotNull(BeautyPlan.of(1f, BeautyCap.FULL))
        val light = checkNotNull(BeautyPlan.of(0.6f, BeautyCap.LIGHT))
        assertTrue(light.taps < full.taps && light.downscale > full.downscale)

        val fader = StrengthFader()
        assertEquals(1f, fader.next(1f, 0))
        assertEquals(0.75f, fader.next(0f, 250))
        assertEquals(0f, fader.next(0f, 5_000))
        assertEquals(0.5f, fader.next(1f, 5_500))
    }

    @Test
    fun 触った1点がカメラの絵のどこかを_描くときと同じ計算で戻す() {
        val shape = SourceShape(1_080, 1_920)
        fun at(rotation: Int, frame: Frame, w: Int, h: Int, x: Float, y: Float, mirrored: Boolean = false) =
            Geometry.sourcePoint(shape.copy(mirrored = mirrored), rotation, frame, w, h, x, y)
        assertPoint(0.25f to 0.1f, at(0, Frame.FULL, 1_080, 1_920, 0.25f, 0.1f))
        assertPoint(0.75f to 0.1f, at(0, Frame.FULL, 1_080, 1_920, 0.25f, 0.1f, mirrored = true))
        // 反時計回りに倒した横の配信。画の左上は、端末を立てたときの右上。
        assertPoint(1f to 0f, at(90, Frame.FULL, 1_920, 1_080, 0f, 0f))
        assertPoint(0f to 1f, at(90, Frame.FULL, 1_920, 1_080, 1f, 1f))
        // 縦の画の上半分に、切り抜いて出している。
        val top = Frame(0f, 0f, 1f, 0.5f)
        assertPoint(0.5f to 0.5f, at(0, top, 1_080, 1_920, 0.5f, 0.25f))
        assertPoint(0f to 0.25f, at(0, top, 1_080, 1_920, 0f, 0f))
        // 枠の外は、いちばん近い端。
        assertPoint(0.5f to 0.75f, at(0, top, 1_080, 1_920, 0.5f, 0.9f))
    }
}
