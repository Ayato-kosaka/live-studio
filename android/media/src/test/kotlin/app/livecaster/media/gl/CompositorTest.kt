package app.livecaster.media.gl

import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FilterChoice
import app.livecaster.core.scene.Frame
import app.livecaster.media.face.ColorFilters
import org.junit.After
import org.junit.Before
import org.junit.Test
import kotlin.math.abs
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** 本物のシェーダーと行列で描いて、出来た画素を見る。 */
class CompositorTest {
    private lateinit var gl: JvmGl
    private lateinit var compositor: Compositor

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

    private val red = 0xFFFF0000
    private val green = 0xFF00FF00
    private val blue = 0xFF0000FF
    private val white = 0xFFFFFFFF

    /** 立っている縦長の絵。左上=赤・右上=緑・左下=青・右下=白。 */
    private fun quadrants(w: Int = 90, h: Int = 160) = gl.textureOf(w, h) { x, y ->
        if (y < h / 2) (if (x < w / 2) red else green) else (if (x < w / 2) blue else white)
    }

    /** テクスチャは上の行から並べてあるので、SurfaceTexture の行列の代わりに上下を返す。 */
    private fun camera(
        texture: Int,
        shape: SourceShape = SourceShape(90, 160),
        rotation: Int = 0,
        frame: Frame = Frame.FULL,
        opacity: Float = 1f,
        radius: Float = 0f,
    ) = DrawItem.Camera(texture, Geometry.FLIP_Y, shape, rotation, frame, opacity, radius)

    private fun draw(w: Int, h: Int, vararg items: DrawItem, effects: EffectSettings = EffectSettings()): Picture {
        val target = gl.createTarget(w, h)
        compositor.draw(items.toList(), ColorStage(ColorAdjust.of(effects), effects.filter), target, w, h)
        return gl.read(target).also { gl.deleteTarget(target) }
    }

    private fun assertColor(expected: Long, actual: IntArray, tolerance: Int = 3) {
        val want = intArrayOf((expected shr 16).toInt() and 0xff, (expected shr 8).toInt() and 0xff, expected.toInt() and 0xff)
        assertTrue(
            (0..2).all { abs(want[it] - actual[it]) <= tolerance },
            "欲しい ${want.toList()} 実際 ${actual.toList()}",
        )
    }

    private fun corners(p: Picture) = listOf(
        p.at(p.width / 8, p.height / 8),
        p.at(p.width * 7 / 8, p.height / 8),
        p.at(p.width / 8, p.height * 7 / 8),
        p.at(p.width * 7 / 8, p.height * 7 / 8),
    )

    private fun assertCorners(p: Picture, vararg expected: Long) = expected.zip(corners(p)).forEach { (e, a) -> assertColor(e, a) }

    @Test
    fun 縦の配信では後ろのカメラがそのまま立つ() {
        assertCorners(draw(108, 192, camera(quadrants())), red, green, blue, white)
    }

    @Test
    fun 前のカメラはOSの鏡像を戻して文字が読める向きにする() {
        val shape = SourceShape(90, 160, mirrored = true)
        assertCorners(draw(108, 192, camera(quadrants(), shape)), green, red, white, blue)
    }

    @Test
    fun 端末を反時計回りに倒した横の配信でも絵が立つ() {
        // 自然な向きの絵で右を向いているもの（右側の列）が、出来上がりの上に来る。
        assertCorners(draw(192, 108, camera(quadrants(), rotation = 90)), green, white, red, blue)
        assertCorners(draw(192, 108, camera(quadrants(), rotation = 270)), blue, red, white, green)
    }

    @Test
    fun ファイルや生成した絵は端末の向きで回さない() {
        val shape = SourceShape(90, 160, followsDevice = false)
        assertCorners(draw(108, 192, camera(quadrants(), shape, rotation = 90)), red, green, blue, white)
    }

    @Test
    fun 枠を満たすように両脇を切り落とし形をゆがめない() {
        // 横長の絵に、真ん中の正方形の印。正方形の枠に描いても正方形のまま。
        val texture = gl.textureOf(160, 90) { x, y -> if (x in 65 until 95 && y in 30 until 60) white else blue }
        val p = draw(90, 90, camera(texture, SourceShape(160, 90)))
        val row = (0 until 90).count { p.at(it, 45)[0] > 128 }
        val column = (0 until 90).count { p.at(45, it)[0] > 128 }
        assertTrue(abs(row - 30) <= 1 && abs(column - 30) <= 1, "$row x $column")
    }

    @Test
    fun 小窓は手前に重なり角が丸く縁の外は下の絵が見える() {
        val main = gl.textureOf(9, 16) { _, _ -> blue }
        val pip = gl.textureOf(9, 16) { _, _ -> red }
        val frame = Frame(0.5f, 0.5f, 0.4f, 0.225f)
        val p = draw(400, 710, camera(main), camera(pip, frame = frame, radius = 1f))
        assertColor(red, p.at(280, 435)) // 中心
        assertColor(blue, p.at(203, 358)) // 四角なら入る左上の角
        assertColor(blue, p.at(100, 100))
    }

    @Test
    fun 貼り付けは並びの後ろが手前で半透明は下と混ざる() {
        val main = gl.textureOf(9, 16) { _, _ -> blue }
        val a = gl.textureOf(4, 4) { _, _ -> red }
        val b = gl.textureOf(4, 4) { _, _ -> 0x80808080 } // 透明度を掛け終えた、半透明の白
        fun picture(t: Int, frame: Frame, opacity: Float = 1f) =
            DrawItem.Picture(t, false, Geometry.FLIP_Y, frame, opacity)
        val p = draw(
            100, 100,
            camera(main),
            picture(a, Frame(0f, 0f, 0.5f, 0.5f)),
            picture(b, Frame(0.25f, 0.25f, 0.5f, 0.5f)),
            picture(a, Frame(0.8f, 0.8f, 0.2f, 0.2f), opacity = 0.5f),
        )
        assertColor(red, p.at(10, 10))
        assertColor(0xFFFF8080, p.at(40, 40)) // 赤の上に半透明の白
        assertColor(0xFF8080FF, p.at(60, 60)) // カメラの上に半透明の白
        assertColor(0xFF800080, p.at(90, 90)) // 濃さ0.5の赤
        assertEquals(255, p.at(90, 90)[3], "配信の画は不透明")
    }

    @Test
    fun 貼り付けは枠の中心を軸に時計回りに回る() {
        val main = gl.textureOf(9, 16) { _, _ -> blue }
        // 上半分だけ赤い、横長の絵。
        val bar = gl.textureOf(8, 8) { _, y -> if (y < 4) red else green }
        val frame = Frame(0.3f, 0.3f, 0.4f, 0.4f, rotationDeg = 90f)
        val p = draw(200, 100, camera(main), DrawItem.Picture(bar, false, Geometry.FLIP_Y, frame, 1f))
        // 80x40 の枠が 40x80 に立ち、上だった側が右に来る。
        assertColor(red, p.at(110, 50))
        assertColor(green, p.at(90, 50))
        assertColor(red, p.at(110, 15))
        assertColor(blue, p.at(65, 50))
    }

    @Test
    fun 色の調整はGPUでもCPUの計算と同じになる() {
        val colors = listOf(0xFF804020, 0xFF20A0E0, 0xFFC8C8C8, 0xFF101010, 0xFFFFE0C0)
        val texture = gl.textureOf(100, 20) { x, _ -> colors[x / 20] }
        for (e in listOf(
            EffectSettings(brightness = 0.5f),
            EffectSettings(contrast = -0.5f, warmth = 0.7f),
            EffectSettings(brightness = -0.8f, contrast = 0.6f, saturation = 0.9f, warmth = -1f),
            EffectSettings(saturation = -1f),
        )) {
            val adjust = checkNotNull(ColorAdjust.of(e))
            val p = draw(100, 20, camera(texture, SourceShape(100, 20)), effects = e)
            colors.forEachIndexed { i, c ->
                val want = adjust.apply(
                    ((c shr 16) and 0xff) / 255f,
                    ((c shr 8) and 0xff) / 255f,
                    (c and 0xff) / 255f,
                )
                val got = p.at(i * 20 + 10, 10)
                for (k in 0..2) assertTrue(abs(want[k] * 255 - got[k]) <= 2, "$e の $i 番: ${want[k] * 255} と ${got[k]}")
            }
        }
    }

    @Test
    fun フィルターは表の計算どおりの色になり弱めると元の色に近づく() {
        for (filter in ColorFilters.all) for (color in listOf(0xFFE6B496, 0xFF5A82BE, 0xFF20A040, 0xFF808080)) {
            val c = floatArrayOf((color shr 16 and 255) / 255f, (color shr 8 and 255) / 255f, (color and 255) / 255f)
            val want = filter.apply(c[0], c[1], c[2])
            val texture = gl.textureOf(16, 16) { _, _ -> color }
            for (amount in listOf(1f, 0.5f)) {
                val p = draw(16, 16, camera(texture, SourceShape(16, 16)), effects = EffectSettings(filter = FilterChoice(filter.id, amount)))
                for (i in 0..2) {
                    val expected = (c[i] + (want[i] - c[i]) * amount) * 255
                    assertTrue(abs(p.at(8, 8)[i] - expected) <= 3, "${filter.label} $amount: ${p.at(8, 8).toList()} / $expected")
                }
            }
            gl.deleteTexture(texture)
        }
    }

    @Test
    fun 顔の補正もフィルターも無ければ描き先を1つも作らない() {
        draw(108, 192, camera(quadrants()))
        assertEquals(0, gl.targets)
    }

    @Test
    fun プレビューは縦横比の違う画面でも全体を入れる() {
        val shared = gl.createTarget(108, 192)
        compositor.draw(listOf(camera(quadrants())), null, shared, 108, 192)
        val screen = gl.createTarget(192, 192)
        gl.screen = screen
        compositor.blit(shared, 192, 192)
        val p = gl.read(screen)
        assertColor(0xFF000000, p.at(20, 96))
        assertColor(red, p.at(60, 40))
        assertColor(white, p.at(130, 150))
    }
}
