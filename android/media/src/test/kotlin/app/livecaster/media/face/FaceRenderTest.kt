package app.livecaster.media.face

import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FaceShape
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Makeup
import app.livecaster.core.scene.SkinCare
import app.livecaster.media.EffectPresets
import app.livecaster.media.gl.DrawItem
import app.livecaster.media.gl.FacePass
import app.livecaster.media.gl.JvmGl
import app.livecaster.media.gl.Picture
import org.junit.After
import org.junit.Before
import org.junit.Test
import java.awt.image.BufferedImage
import javax.imageio.ImageIO
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.sqrt
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

/**
 * 実在しない人の CG（`src/test/resources/face`、作り方は `docs/beauty.md`）に、本物のシェーダーで補正をかけて画素を測る。
 */
class FaceRenderTest {
    private lateinit var gl: JvmGl

    @Before
    fun open() {
        gl = JvmGl.openOrSkip()
    }

    @After
    fun close() {
        if (::gl.isInitialized) gl.close()
    }

    private inner class Shot(name: String) : AutoCloseable {
        val image: BufferedImage = checkNotNull(FaceRenderTest::class.java.getResourceAsStream("/face/$name.jpg")).use(ImageIO::read)
        val tape = FaceTape.open(name)
        val lab = FaceLab(gl, tape)
        val texture = FaceLab.load(gl, image)
        val faces = lab.settle(texture, W, H)
        val before = lab.render(texture, W, H, faces, EffectSettings())

        fun render(settings: EffectSettings) = lab.render(texture, W, H, faces, settings)

        override fun close() {
            lab.close()
            gl.deleteTexture(texture)
        }
    }

    private fun FaceView.at(i: Int) = viewX(points[i * 3], points[i * 3 + 1]) to viewY(points[i * 3], points[i * 3 + 1])

    private fun Picture.luma(x: Int, y: Int) = at(x, y).let { 0.2126 * it[0] + 0.7152 * it[1] + 0.0722 * it[2] }

    private fun Picture.differs(other: Picture, x: Int, y: Int) = (0..2).maxOf { abs(at(x, y)[it] - other.at(x, y)[it]) }

    /** 縦か横の白い線だけの絵を、同じ顔の点で描いて、線がどこへ動いたかを測る。 */
    private fun Shot.lineShift(settings: EffectSettings, at: Int, vertical: Boolean): (Int) -> Double {
        val lines = gl.textureOf(W, H) { x, y -> if (abs((if (vertical) x else y) - at) <= 2) 0xFFFFFFFF else 0xFF000000 }
        val p = lab.render(lines, W, H, faces, settings)
        gl.deleteTexture(lines)
        return { along ->
            var sum = 0.0
            var weight = 0.0
            for (d in -90..90) {
                val v = if (vertical) (at + d).takeIf { it in 0 until W }?.let { p.luma(it, along) } else (at + d).takeIf { it in 0 until H }?.let { p.luma(along, it) }
                if (v == null || v < 40) continue
                sum += v * d
                weight += v
            }
            if (weight == 0.0) 0.0 else sum / weight
        }
    }

    @Test
    fun 小顔を強めるほど頬とあごの幅が狭まる() {
        Shot("front").use { shot ->
            val face = shot.faces.single()
            // 頬・口の高さ・あごの、左右の輪郭の点。
            for ((name, pair, range) in listOf(
                Triple("頬", 93 to 323, 10.0..17.0),
                Triple("口の横", 58 to 288, 14.0..23.0),
                Triple("あごの横", 136 to 365, 12.0..24.0),
            )) {
                val (lx, ly) = face.at(pair.first)
                val (rx, ry) = face.at(pair.second)
                val narrowed = listOf(0.5f, 1f).map { k ->
                    val settings = EffectSettings(shape = FaceShape(slim = k))
                    val left = shot.lineShift(settings, lx.toInt(), vertical = true)(ly.toInt())
                    val right = shot.lineShift(settings, rx.toInt(), vertical = true)(ry.toInt())
                    (left - right) / (rx - lx) * 100
                }
                println("小顔 $name 50→%.1f%% 100→%.1f%%".format(narrowed[0], narrowed[1]))
                assertTrue(narrowed[1] in range, "$name: ${narrowed[1]}")
                assertTrue(narrowed[0] in narrowed[1] * 0.35..narrowed[1] * 0.65, "$name: 半分の強さで ${narrowed[0]}")
            }
        }
    }

    @Test
    fun 小顔をいちばん強くしても顔から離れた背景の直線は曲がらない() {
        Shot("front").use { shot ->
            val face = shot.faces.single()
            val settings = EffectSettings(shape = FaceShape(slim = 1f))
            val rows = (0 until H step 8).toList()
            // 輪郭から顔の幅の何割離れた線か。
            for ((away, limit) in listOf(0.25f to 8.0, 0.45f to 4.0, 0.62f to 1.5)) {
                val worst = listOf(-1, 1).maxOf { side ->
                    val x = (face.cx + side * (0.5f + away) * face.size).toInt()
                    if (x !in 4 until W - 4) return@maxOf 0.0
                    val shift = shot.lineShift(settings, x, vertical = true)
                    rows.maxOf { abs(shift(it)) }
                }
                println("背景 輪郭から顔幅の%.0f%%: 最大 %.2f 画素（顔の幅 %.0f 画素）".format(away * 100, worst, face.size))
                assertTrue(worst <= limit, "$away: $worst")
            }
        }
    }

    @Test
    fun 顔から離れた画素は1つも変わらない() {
        Shot("front").use { shot ->
            val face = shot.faces.single()
            val after = shot.render(EVERYTHING)
            var changed = 0
            for (y in 0 until H step 3) for (x in 0 until W step 3) {
                if (max(abs(face.localX(x.toFloat(), y.toFloat())), abs(face.localY(x.toFloat(), y.toFloat()))) < 1.35f) continue
                if (shot.before.differs(after, x, y) > 1) changed++
            }
            assertEquals(0, changed)
        }
    }

    /** 細かい粒（毛穴）と、しみ・くすみの大きさのむらを分けて、[center] のまわりの強さを測る。 */
    private fun Picture.texture(center: Pair<Float, Float>, half: Int): Pair<Double, Double> {
        val cx = center.first.toInt()
        val cy = center.second.toInt()
        fun box(x: Int, y: Int, r: Int): Double {
            var s = 0.0
            for (j in -r..r) for (i in -r..r) s += luma(x + i, y + j)
            return s / ((2 * r + 1) * (2 * r + 1))
        }
        var fine = 0.0
        var patchy = 0.0
        var n = 0
        for (y in cy - half..cy + half step 2) for (x in cx - half..cx + half step 2) {
            val soft = box(x, y, 1)
            fine += (luma(x, y) - soft).let { it * it }
            patchy += (box(x, y, 2) - box(x, y, 9)).let { it * it }
            n++
        }
        return sqrt(fine / n) to sqrt(patchy / n)
    }

    @Test
    fun なめらかさはむらを減らし毛穴の粒を残し目と唇とまゆに触らない() {
        for (name in listOf("front", "dark")) Shot(name).use { shot ->
            val face = shot.faces.single()
            val after = shot.render(EffectSettings(smoothing = 1f))
            val cheek = face.at(CHEEK)
            val (fine0, patchy0) = shot.before.texture(cheek, 26)
            for ((k, patchy, fine) in listOf(Triple(0.5f, 0.85, 0.6), Triple(1f, 0.65, 0.35))) {
                val (fine1, patchy1) = shot.render(EffectSettings(smoothing = k)).texture(cheek, 26)
                println("$name 肌 $k: むら %.0f%% 粒 %.0f%%".format(patchy1 / patchy0 * 100, fine1 / fine0 * 100))
                assertTrue(patchy1 < patchy0 * patchy, "$name $k むらが減らない: $patchy0 → $patchy1")
                assertTrue(fine1 > fine0 * fine, "$name $k 粒が消えた: $fine0 → $fine1")
            }
            for ((part, i) in listOf("瞳" to 468, "瞳" to 473, "下唇" to 17 - 1, "眉" to 105)) {
                val (x, y) = face.at(i)
                val worst = (-3..3).maxOf { dy -> (-3..3).maxOf { dx -> shot.before.differs(after, x.toInt() + dx, y.toInt() + dy) } }
                assertTrue(worst <= if (part == "眉") 14 else 6, "$name $part: $worst")
            }
        }
    }

    /** 剃り跡をならすと、毛が溶けて口のまわりのあざに見える。CG の人にはひげが無いので、あごに描き足して測る。 */
    @Test
    fun ひげと剃り跡はならさない() {
        Shot("front").use { shot ->
            val face = shot.faces.single()
            val (cx, cy) = face.at(CHIN_FRONT)
            val random = java.util.Random(7)
            val hairs = BufferedImage(W, H, BufferedImage.TYPE_INT_RGB).apply { createGraphics().drawImage(shot.image, 0, 0, null) }
            repeat(700) {
                val x = (cx + (random.nextFloat() - 0.5f) * 70).toInt()
                val y = (cy + (random.nextFloat() - 0.5f) * 36).toInt()
                for (d in 0..2) hairs.setRGB(x, y + d, 0x5A463C)
            }
            val texture = FaceLab.load(gl, hairs)
            fun strength(k: Float) = shot.lab.render(texture, W, H, shot.faces, EffectSettings(smoothing = k)).texture(cx to cy, 12)
            val (fine0, patchy0) = strength(0f)
            val (fine1, patchy1) = strength(1f)
            gl.deleteTexture(texture)
            println("ひげ なめらかさ100: 粒 %.0f%% 濃淡 %.0f%%".format(fine1 / fine0 * 100, patchy1 / patchy0 * 100))
            assertTrue(fine1 > fine0 * 0.85 && patchy1 > patchy0 * 0.8, "$fine0 → $fine1、$patchy0 → $patchy1")
        }
    }

    /** 「掛けても何も感じない」に戻さない。いちばん弱い組み合わせでも、輪郭と目がひと目で変わる。 */
    @Test
    fun いちばん弱い組み合わせでも輪郭と目が分かるだけ変わる() {
        Shot("front").use { shot ->
            val face = shot.faces.single()
            val settings = EffectSettings(shape = EffectPresets.all.first().settings.shape)
            fun width(a: Int, b: Int): Double {
                val (lx, ly) = face.at(a)
                val (rx, ry) = face.at(b)
                val left = shot.lineShift(settings, lx.toInt(), vertical = true)(ly.toInt())
                val right = shot.lineShift(settings, rx.toInt(), vertical = true)(ry.toInt())
                return (right - left) / (rx - lx) * 100
            }
            val jaw = width(58, 288)
            val eye = width(33, 133)
            println("ナチュラル: 口の横の幅 %.1f%%、目の幅 %.1f%%".format(jaw, eye))
            assertTrue(jaw < -10, "$jaw")
            assertTrue(eye > 7, "$eye")
        }
    }

    @Test
    fun 肌の明るさは濃い肌でも白くつぶさない() {
        Shot("dark").use { shot ->
            val face = shot.faces.single()
            val after = shot.render(EffectSettings(skin = SkinCare(brightness = 1f)))
            val (x, y) = face.at(CHEEK)
            val a = shot.before.at(x.toInt(), y.toInt())
            val b = after.at(x.toInt(), y.toInt())
            println("濃い肌の明るさ100: ${a.toList()} → ${b.toList()}")
            assertTrue(b[1] > a[1] && b[1] < a[1] * 1.7, "${a.toList()} → ${b.toList()}")
            // 色味は変えない。
            assertTrue(abs(a[0].toDouble() / a[2] - b[0].toDouble() / b[2]) < 0.35)
        }
    }

    @Test
    fun メイクは唇と頬の色をひと目で分かるだけ変える() {
        Shot("front").use { shot ->
            val face = shot.faces.single()
            val strengths = MakeupLooks.all.map { look ->
                val after = shot.render(EffectSettings(makeup = Makeup(look.id, 1f)))
                val (x, y) = face.at(17 - 1)
                val lip = shot.before.differs(after, x.toInt(), y.toInt() - 4)
                val (fx, fy) = face.at(FOREHEAD)
                assertTrue(shot.before.differs(after, fx.toInt(), fy.toInt()) <= 2, "${look.label} が額に付いた")
                lip
            }
            println("唇の変化 ${MakeupLooks.all.map { it.label }.zip(strengths)}")
            assertTrue(strengths.first() >= 8 && strengths.last() >= 60, "$strengths")
        }
    }

    @Test
    fun 二人いても別々の顔として両方に効く() {
        Shot("two").use { shot ->
            assertEquals(2, shot.faces.size)
            assertEquals(2, shot.faces.map { it.id }.toSet().size)
            val after = shot.render(EffectSettings(makeup = Makeup("stage", 1f)))
            for (face in shot.faces) {
                val (x, y) = face.at(17 - 1)
                assertTrue(shot.before.differs(after, x.toInt(), y.toInt() - 2) > 40)
            }
        }
    }

    @Test
    fun 横を向いた顔でも全部を最大にして破れない() {
        Shot("turned").use { shot ->
            assertTrue(abs(shot.faces.single().pose.yawDeg) > 15)
            // 明るい灰色だけの絵。暗い所が出たら、絵の外を拾ったか、面が抜けている。
            val gray = gl.textureOf(W, H) { _, _ -> 0xFFA0A0A0 }
            val after = shot.lab.render(gray, W, H, shot.faces, EffectSettings(shape = EVERYTHING.shape))
            var holes = 0
            for (y in 0 until H) for (x in 0 until W) if (abs(after.luma(x, y) - 160) > 3) holes++
            gl.deleteTexture(gray)
            assertEquals(0, holes)
        }
    }

    @Test
    fun 角の丸い小窓でも補正が効き窓の外にはみ出さない() {
        Shot("front").use { shot ->
            val background = gl.textureOf(16, 16) { _, _ -> 0xFF0000FF }
            fun draw(settings: EffectSettings): Picture {
                val look = FaceBudget().next(settings, FaceLab.COOL, 0)
                val target = gl.createTarget(360, 640)
                val pip = shot.lab.item(shot.texture, W, H, Frame(0.5f, 0.1f, 0.4f, 0.4f), radius = 0.2f, face = look?.let { FacePass(it, shot.faces) })
                val back: DrawItem = shot.lab.item(background, 16, 16)
                shot.lab.compositor.draw(listOf(back, pip), null, target, 360, 640)
                return gl.read(target).also { gl.deleteTarget(target) }
            }
            val off = draw(EffectSettings())
            val on = draw(EVERYTHING)
            var inside = 0
            for (y in 0 until 640) for (x in 0 until 360) {
                val differs = off.differs(on, x, y) > 6
                val within = x in 179..325 && y in 63..321
                if (within) { if (differs) inside++ } else assertTrue(!differs, "窓の外 $x,$y")
            }
            assertTrue(inside > 3_000, "$inside")
            // 角は、うしろの青のまま。
            assertTrue(on.at(181, 65)[2] > 240 && on.at(181, 65)[0] < 12)
        }
    }

    @Test
    fun 顔が消えるとゆっくり戻り補正をやめると描き先が残らない() {
        Shot("front").use { shot ->
            val scout = shot.lab.scout
            val item = shot.lab.item(shot.texture, W, H)
            fun look(frame: Int) = scout.look(item, shot.lab.compositor.facePainter(), (24 + frame) * 33_333_333L + 1, 15)
            assertEquals(1f, look(0).single().strength)
            shot.tape.empty = true
            val fading = (1..20).map { look(it).firstOrNull()?.strength ?: 0f }
            assertTrue(fading.zipWithNext().all { (a, b) -> b <= a + 1e-4f && a - b < 0.4f }, "$fading")
            assertEquals(0f, fading.last())
            shot.render(EVERYTHING)
            assertTrue(gl.targets > 0)
            scout.close()
            shot.lab.compositor.releaseFaces()
            shot.lab.scout = shot.lab.newScout()
            assertEquals(0, gl.targets)
        }
    }

    @Test
    fun 飾りは頭の上に出て顔の真ん中を隠さない() {
        Shot("front").use { shot ->
            val face = shot.faces.single()
            for (id in listOf("cat", "flowers")) {
                val after = shot.render(EffectSettings(accessory = assertNotNull(Accessories.find(id)).id))
                val (x, y) = face.at(FacePoint.NOSE_TIP)
                assertTrue(shot.before.differs(after, x.toInt(), y.toInt()) <= 1)
                val top = (face.at(FacePoint.TOP).second).toInt()
                val changed = (0 until top).sumOf { yy -> (0 until W step 4).count { xx -> shot.before.differs(after, xx, yy) > 20 } }
                assertTrue(changed > 300, "$id: $changed")
            }
        }
    }

    private companion object {
        const val W = 720
        const val H = 1280
        const val CHEEK = 50
        const val FOREHEAD = 151
        const val CHIN_FRONT = 199
        val EVERYTHING = EffectSettings(
            smoothing = 1f,
            shape = FaceShape(1f, 1f, 1f, 1f, 1f, 1f, 0.5f, 1f, 1f, 1f, 0.5f, 1f),
            skin = SkinCare(1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f),
            makeup = Makeup("stage", 1f),
        )
    }
}
