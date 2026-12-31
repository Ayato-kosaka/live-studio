package app.livecaster.media.face

import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FaceShape
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Makeup
import app.livecaster.core.scene.SkinCare
import app.livecaster.media.EffectPresets
import app.livecaster.media.engine.FaceDesk
import app.livecaster.media.engine.FaceScout
import app.livecaster.media.gl.Compositor
import app.livecaster.media.gl.DrawItem
import app.livecaster.media.gl.Geometry
import app.livecaster.media.gl.GlApi
import app.livecaster.media.gl.JvmGl
import app.livecaster.media.gl.Mesh
import app.livecaster.media.gl.Picture
import app.livecaster.media.gl.RenderTarget
import app.livecaster.media.gl.SourceShape
import app.livecaster.media.gl.ViewSpace
import org.junit.After
import org.junit.Before
import org.junit.Test
import java.awt.image.BufferedImage
import java.io.File
import javax.imageio.ImageIO
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 配信で起きる場面（引き・端・向き・解像度・人の出入り・使わないとき）でも、顔の補正が崩れないこと。 */
class FaceSceneTest {
    private lateinit var gl: JvmGl

    @Before
    fun open() {
        gl = JvmGl.openOrSkip()
    }

    @After
    fun close() {
        if (::gl.isInitialized) gl.close()
    }

    private fun image(name: String): BufferedImage =
        checkNotNull(FaceSceneTest::class.java.getResourceAsStream("/face/$name.jpg")).use(ImageIO::read)

    private fun Picture.luma(x: Int, y: Int) = at(x, y).let { 0.2126 * it[0] + 0.7152 * it[1] + 0.0722 * it[2] }

    private fun Picture.differs(other: Picture, x: Int, y: Int) = (0..2).maxOf { abs(at(x, y)[it] - other.at(x, y)[it]) }

    private fun FaceView.at(i: Int) = viewX(points[i * 3], points[i * 3 + 1]) to viewY(points[i * 3], points[i * 3 + 1])

    /** 顔の点 [i] の高さ（縦なら左右の位置）にある絵が、補正でどれだけ動いたか。黒地に白い線を1本引いて測る。 */
    private fun FaceLab.shift(face: FaceView, i: Int, w: Int, h: Int, shape: FaceShape, vertical: Boolean): Double {
        val (px, py) = face.at(i)
        val x = px.toInt()
        val y = py.toInt()
        val lines = gl.textureOf(w, h) { u, v -> if (abs(if (vertical) u - x else v - y) <= 2) 0xFFFFFFFF else 0xFF000000 }
        val p = render(lines, w, h, listOf(face), EffectSettings(shape = shape))
        gl.deleteTexture(lines)
        val reach = (face.size * 0.3f).toInt()
        var sum = 0.0
        var weight = 0.0
        for (d in -reach..reach) {
            val u = if (vertical) x + d else x
            val v = if (vertical) y else y + d
            if (u !in 0 until w || v !in 0 until h) continue
            val light = p.luma(u, v).takeIf { it >= 40 } ?: continue
            sum += light * d
            weight += light
        }
        return if (weight == 0.0) 0.0 else sum / weight
    }

    private fun FaceLab.cheekNarrowing(face: FaceView, w: Int, h: Int): Double {
        val slim = FaceShape(slim = 1f)
        return (shift(face, 93, w, h, slim, true) - shift(face, 323, w, h, slim, true)) / (face.at(323).first - face.at(93).first)
    }

    @Test
    fun 引いて小さく映った顔も見つけて同じ割合で細くする() {
        val image = image("small")
        val lab = FaceLab(gl, FaceTape.open("small"))
        val texture = FaceLab.load(gl, image)
        val face = lab.settle(texture, 720, 1280).single()
        println("小さい顔: 幅 %.0f 画素（画面の幅の %.0f%%）".format(face.size, face.size / 7.2))
        assertTrue(face.size < 0.14f * 720, "${face.size}")
        val narrowed = lab.cheekNarrowing(face, 720, 1280)
        assertTrue(narrowed in 0.08..0.22, "$narrowed")
        val (x, y) = face.at(16)
        val before = lab.render(texture, 720, 1280, listOf(face), EffectSettings())
        val after = lab.render(texture, 720, 1280, listOf(face), EffectSettings(makeup = Makeup("stage", 1f)))
        assertTrue(before.differs(after, x.toInt(), y.toInt() - 1) > 30)
        lab.close()
    }

    @Test
    fun 探す場所は絵の全体を重なりを持って覆う() {
        assertEquals(1, Roi.sections(1000, 1100).size)
        for ((w, h) in listOf(1080 to 1920, 1920 to 1080, 720 to 1280, 1440 to 1080)) {
            val parts = Roi.sections(w, h).drop(1)
            val short = minOf(w, h).toFloat()
            for (along in 0..maxOf(w, h) step 10) {
                val covering = parts.filter { abs((if (w > h) it.cx else it.cy) - along) <= it.size / 2 + 0.5f }
                assertTrue(covering.isNotEmpty(), "$w x $h の $along")
            }
            // 短い辺の3割の顔が、どこにあっても、どれか1つに切れずに入る。
            for (at in 0..(maxOf(w, h) - (short * 0.3f).toInt()) step 10) {
                assertTrue(parts.any { val c = if (w > h) it.cx else it.cy; at >= c - it.size / 2 - 1 && at + short * 0.3f <= c + it.size / 2 + 1 })
            }
        }
    }

    @Test
    fun 横向きで顔が画面の端にあっても絵の外を引き込まない() {
        val image = image("edge")
        val lab = FaceLab(gl, FaceTape.open("edge"))
        val texture = FaceLab.load(gl, image)
        val face = lab.settle(texture, 1280, 720).single()
        assertTrue(face.at(234).first < 0.2f * face.size, "端に寄っていない")
        // いちばん外の2画素だけ赤い絵。外を引き込むと、端の赤が中へ延びる。
        val framed = gl.textureOf(1280, 720) { x, y -> if (x < 2 || y < 2 || x >= 1278 || y >= 718) 0xFFFF0000 else 0xFF808080 }
        val after = lab.render(framed, 1280, 720, listOf(face), EffectSettings(shape = STRONG))
        var widest = 0
        for (y in 20 until 700) widest = maxOf(widest, (0 until 60).count { after.at(it, y)[0] > 200 && after.at(it, y)[1] < 90 })
        println("端の赤い線の太さ: $widest 画素（元は 2）")
        assertTrue(widest <= 4, "$widest")
        // 端でない側の頬は、ふだんどおり細くなる。
        val right = lab.shift(face, 323, 1280, 720, FaceShape(slim = 1f), true) / face.size
        assertTrue(right < -0.05, "$right")
        lab.close()
    }

    @Test
    fun 端末の向きと左右の反転が違っても同じ仕上がりになる() {
        val upright = image("front")
        val looks = listOf(
            SourceShape(720, 1280) to 0,
            SourceShape(720, 1280, mirrored = true) to 0,
            SourceShape(720, 1280, mirrored = true) to 180,
            SourceShape(1280, 720) to 90,
            SourceShape(1280, 720, mirrored = true) to 90,
            SourceShape(1280, 720, mirrored = true) to 270,
        ).map { (source, rotation) ->
            // その向きで届くはずの絵を、立てた絵から作る。
            val back = Geometry.invert(ViewSpace(source, rotation, Geometry.FLIP_Y).toTexture)
            val texture = gl.textureOf(source.width, source.height) { x, y ->
                // 絵は上の行から送るので、テクスチャの縦の座標は行の番号と同じ向き。
                val (u, v) = Geometry.map(back, (x + 0.5f) / source.width, (y + 0.5f) / source.height)
                upright.getRGB((u - 0.5f).roundToInt().coerceIn(0, 719), (v - 0.5f).roundToInt().coerceIn(0, 1279)).toLong() or 0xff000000L
            }
            val lab = FaceLab(gl, FaceTape.open("front")).apply { turned = source to rotation }
            val face = lab.settle(texture, 720, 1280).single()
            val picture = lab.render(texture, 720, 1280, listOf(face), FULL)
            val place = listOf(33, 263, 61, 291, 152).map { face.at(it) }
            lab.close()
            gl.deleteTexture(texture)
            Triple("$rotation 度 反転 ${source.mirrored}", place, picture)
        }
        val (_, place, picture) = looks.first()
        for ((name, other, drawn) in looks.drop(1)) {
            val off = place.zip(other).maxOf { (a, b) -> hypot(a.first - b.first, a.second - b.second) }
            var sum = 0.0
            var n = 0
            for (y in 200 until 1000 step 5) for (x in 60 until 660 step 5) {
                sum += picture.differs(drawn, x, y)
                n++
            }
            println("$name: 点のずれ %.2f 画素、色の差の平均 %.2f".format(off, sum / n))
            assertTrue(off < 1f, "$name: $off")
            assertTrue(sum / n < 2.0, "$name: ${sum / n}")
        }
    }

    @Test
    fun 解像度が違っても同じ割合だけ効く() {
        val base = image("front")
        val results = listOf(720 to 1280, 1080 to 1920).map { (w, h) ->
            val image = BufferedImage(w, h, BufferedImage.TYPE_INT_RGB).apply {
                createGraphics().apply {
                    setRenderingHint(java.awt.RenderingHints.KEY_INTERPOLATION, java.awt.RenderingHints.VALUE_INTERPOLATION_BICUBIC)
                    drawImage(base, 0, 0, w, h, null)
                }
            }
            val lab = FaceLab(gl, FaceTape.open("front"))
            val texture = FaceLab.load(gl, image)
            val face = lab.settle(texture, w, h).single()
            val after = lab.render(texture, w, h, listOf(face), FULL)
            val colors = listOf(50, 280, 16, 151).map { i ->
                val (x, y) = face.at(i)
                val r = w / 180
                DoubleArray(3) { k -> (-r..r).flatMap { dy -> (-r..r).map { dx -> after.at(x.toInt() + dx, y.toInt() + dy)[k] } }.average() }
            }
            Triple(lab.cheekNarrowing(face, w, h), face.size / w, colors).also {
                lab.close()
                gl.deleteTexture(texture)
            }
        }
        val (small, large) = results
        println("頬の細さ 720p %.1f%% / 1080p %.1f%%".format(small.first * 100, large.first * 100))
        assertEquals(small.first, large.first, 0.01)
        assertEquals(small.second, large.second, 0.004f)
        for ((a, b) in small.third.zip(large.third)) for (k in 0..2) assertEquals(a[k], b[k], 5.0)
    }

    @Test
    fun 小顔は幅だけでなく縦も短くする() {
        val image = image("front")
        val lab = FaceLab(gl, FaceTape.open("front"))
        val face = lab.settle(FaceLab.load(gl, image), 720, 1280).single()
        val chin = lab.shift(face, FacePoint.CHIN, 720, 1280, FaceShape(slim = 1f), false) / face.size
        val mouth = lab.shift(face, 13, 720, 1280, FaceShape(slim = 1f), false) / face.size
        println("小顔100: あご先 %.1f%%、口 %.1f%% 上がる（顔の幅に対して）".format(-chin * 100, -mouth * 100))
        assertTrue(chin in -0.10..-0.05, "$chin")
        assertTrue(mouth in -0.06..-0.015, "$mouth")
        lab.close()
    }

    @Test
    fun まゆのメイクは生えている所だけを濃くし離れた肌を塗らない() {
        val image = image("front")
        val lab = FaceLab(gl, FaceTape.open("front"))
        val texture = FaceLab.load(gl, image)
        val face = lab.settle(texture, 720, 1280).single()
        val before = lab.render(texture, 720, 1280, listOf(face), EffectSettings())
        // まゆの形だけを塗る。
        val makeup = Makeup("stage", 1f, lip = 0f, cheek = 0f, shadow = 0f, liner = 0f)
        val after = lab.render(texture, 720, 1280, listOf(face), EffectSettings(makeup = makeup))
        for (i in listOf(105, 334)) {
            val (x, y) = face.at(i)
            val column = (-4..24).map { d -> before.luma(x.toInt(), y.toInt() + d) to after.luma(x.toInt(), y.toInt() + d) }
            val hair = column.minBy { it.first }
            val skin = column.maxOf { it.first }
            println("まゆ $i: 毛 ${hair.first.roundToInt()} → ${hair.second.roundToInt()}、肌の最大の変化 %.0f".format(column.filter { it.first > skin * 0.93 }.maxOf { it.first - it.second }))
            assertTrue(hair.second < hair.first - 4, "$hair")
            assertTrue(column.filter { it.first > skin * 0.93 }.all { it.first - it.second < skin * 0.10 }, "$column")
            // 濃くした分は、毛から離れるほど減る。途中でまた濃くなると、二本目のまゆに見える。
            val from = column.indexOf(hair)
            val added = (from downTo (from - 9).coerceAtLeast(0)).map { column[it].first - column[it].second }
            assertTrue(added.drop(3).zipWithNext().all { (near, far) -> far <= near + 4 }, "$added")
        }
        lab.close()
    }

    @Test
    fun 二人のうち一人が消えても残った人は変わらず消えた人はなめらかに戻る() {
        val image = image("two")
        val lab = FaceLab(gl, FaceTape.open("two"))
        val texture = FaceLab.load(gl, image)
        val seen = lab.settle(texture, 720, 1280)
        assertEquals(2, seen.size)
        val points = seen.map { f -> FloatArray(FaceMesh.POINTS * 3) { i -> f.at(i / 3).let { (x, y) -> if (i % 3 == 0) x else if (i % 3 == 1) y else f.points[i] * f.size } } }
        val colors = seen.map { FaceColors(it.skin.copyOf(), it.lip.copyOf()) }
        val tracker = FaceTracker()
        fun frame(n: Int, second: Boolean): List<FaceView> {
            val ids = tracker.requests(3).map { it.first }.filter { it > 0 }
            val samples = (0..1).mapNotNull { i ->
                val id = if (n == 0) -(i + 1) else ids.getOrNull(i) ?: return@mapNotNull null
                FaceSample(id, points[i], if (i == 1 && !second) 0f else 1f, colors[i])
            }
            tracker.accept(FaceReport(n * STEP_NS, samples, null, "camera"))
            return tracker.frame(n * STEP_NS)
        }
        for (n in 0..20) frame(n, second = true)
        val original = lab.render(texture, 720, 1280, emptyList(), EffectSettings())
        val stays = seen[0]
        val leaves = seen[1]
        fun around(f: FaceView) = (-12..18).flatMap { r -> (-9..9).map { c -> f.viewX(c / 40f, r / 40f).toInt().coerceIn(0, 719) to f.viewY(c / 40f, r / 40f).toInt().coerceIn(0, 1279) } }
        fun change(a: Picture, b: Picture, f: FaceView) = around(f).map { (x, y) -> a.differs(b, x, y) }.average()
        var last = lab.render(texture, 720, 1280, frame(21, second = true), FULL)
        val whole = change(last, original, leaves)
        var worst = 0.0
        var shaken = 0.0
        for (n in 22..40) {
            val faces = frame(n, second = false)
            val now = lab.render(texture, 720, 1280, faces, FULL)
            worst = maxOf(worst, change(now, last, leaves))
            shaken = maxOf(shaken, change(now, last, stays))
            last = now
        }
        println("消えた人: 補正の強さ %.1f のうち1コマで最大 %.1f 変わり、終わりは元との差 %.2f。残った人の1コマの変化 %.2f".format(whole, worst, change(last, original, leaves), shaken))
        assertEquals(1, tracker.count)
        assertTrue(worst < whole * 0.4, "$worst / $whole")
        assertTrue(shaken < whole * 0.06, "$shaken")
        // 残った人の首の肌をそろえる処理が、となりの肌へわずかに届く。
        assertTrue(change(last, original, leaves) < 1.5)
        lab.close()
    }

    /** 描く・置くの命令を数える。 */
    private class Counting(private val real: JvmGl) : GlApi by real {
        var draws = 0
        var made = 0

        override fun drawQuad() {
            draws++
            real.drawQuad()
        }

        override fun drawMesh(mesh: Mesh, first: Int, count: Int) {
            draws++
            real.drawMesh(mesh, first, count)
        }

        override fun createTarget(width: Int, height: Int, colors: Int): RenderTarget {
            made++
            return real.createTarget(width, height, colors)
        }

        override fun createTexture(external: Boolean): Int {
            made++
            return real.createTexture(external)
        }

        override fun createMesh(movingSize: Int, fixedSize: Int, fixed: FloatArray, indices: ShortArray): Mesh {
            made++
            return real.createMesh(movingSize, fixedSize, fixed, indices)
        }
    }

    @Test
    fun 使わないあいだは検出もスレッドも置き場も描く命令も増えない() {
        val counting = Counting(gl)
        val compositor = Compositor(counting)
        var opened = 0
        var closed = 0
        var threads = 0
        val tape = FaceTape.open("front")
        val desk = FaceDesk(
            counting, compositor,
            openNets = {
                opened++
                object : FaceNets by tape {
                    override fun close() {
                        closed++
                    }
                }
            },
            work = {
                threads++
                object : FaceScout.Work {
                    override fun run(block: () -> Unit) = block()

                    override fun close() {
                        threads--
                    }
                }
            },
        )
        val texture = FaceLab.load(gl, image("front"))
        val target = gl.createTarget(720, 1280)
        val plain = DrawItem.Camera(texture, Geometry.FLIP_Y, SourceShape(720, 1280, followsDevice = false), 0, Frame.FULL, 1f)
        fun frames(settings: EffectSettings, from: Int, count: Int) {
            for (n in from until from + count) {
                val look = desk.plan(settings, FaceLab.COOL, n * 33L)
                val item = if (look == null) plain else desk.put(plain, look, n * 33_333_333L + 1)
                compositor.draw(listOf(item), FaceLab.stage(settings), target, 720, 1280)
            }
        }

        fun nothing(settings: EffectSettings, from: Int) {
            counting.draws = 0
            counting.made = 0
            frames(settings, from, 10)
            assertEquals(10, counting.draws, "カメラの絵を1回ずつ描くだけ")
            assertEquals(0, counting.made)
            assertTrue(!desk.active)
        }
        assertNull(desk.plan(EffectSettings(), FaceLab.COOL, 0))
        nothing(EffectSettings(), 0)
        nothing(EffectSettings(brightness = 0.5f, warmth = -0.3f), 10)
        assertEquals(0, opened + threads)
        val held = gl.targets

        frames(FULL, 20, 30)
        assertTrue(desk.active && opened == 1 && threads == 1 && gl.targets > held)
        // 切ると、すぐ全部を返す。
        frames(EffectSettings(), 60, 1)
        nothing(EffectSettings(), 61)
        assertEquals(1, closed)
        assertEquals(0, threads)
        assertEquals(held, gl.targets)

        // 形だけのときに持つのは、検出用の小さい絵1枚だけ。肌とメイクの下ごしらえはしない。
        frames(EffectSettings(shape = FaceShape(slim = 1f)), 80, 20)
        assertTrue(desk.active)
        assertEquals(held + 1, gl.targets)
        frames(EffectSettings(), 120, 1)
        assertEquals(held, gl.targets)
        compositor.close()
    }

    /** 前後のカメラを同時に映すときの、本体と同じ道すじ（どちらに掛けるか → 検出 → 合成）。 */
    @Test
    fun 小窓の前のカメラに補正がかかり入れ替えても前のカメラに付いていく() {
        val front = FaceLab.load(gl, image("front"))
        val back = gl.textureOf(720, 1280) { x, y -> if ((x / 40 + y / 40) % 2 == 0) 0xFF4080C0 else 0xFF203040 }
        val textures = mapOf(CameraFacing.FRONT to front, CameraFacing.BACK to back)
        val inset = Frame(0.55f, 0.05f, 0.4f, 0.4f)
        val target = gl.createTarget(720, 1280)

        fun picture(main: CameraFacing, settings: EffectSettings): Picture {
            val compositor = Compositor(gl)
            val desk = FaceDesk(gl, compositor, openNets = { FaceTape.open("front") }, work = { Here(mutableListOf()) })
            val pip = CameraFacing.entries.first { it != main }
            for (n in 0..24) {
                val look = desk.plan(settings, FaceLab.COOL, n * 33L)
                val corrected = FaceDesk.corrected(main, pip) { it }
                val items = listOf(main to Frame.FULL, pip to inset).map { (facing, frame) ->
                    val plain = DrawItem.Camera(
                        textures.getValue(facing), Geometry.FLIP_Y, SourceShape(720, 1280, followsDevice = false), 0, frame, 1f,
                        cornerRadius = if (facing == pip) 0.1f else 0f,
                    )
                    if (look == null || facing != corrected) plain else desk.put(plain, look, n * 33_333_333L + 1)
                }
                compositor.draw(items, FaceLab.stage(settings), target, 720, 1280)
            }
            desk.close()
            compositor.close()
            return gl.read(target)
        }
        fun changed(main: CameraFacing): Pair<Int, Int> {
            val off = picture(main, EffectSettings())
            val on = picture(main, EffectPresets.all.first().settings.copy(brightness = 0f))
            var inside = 0
            var outside = 0
            for (y in 0 until 1280 step 2) for (x in 0 until 720 step 2) if (off.differs(on, x, y) > 6) {
                if (x in 395..685 && y in 62..578) inside++ else outside++
            }
            return inside to outside
        }
        val asInset = changed(CameraFacing.BACK)
        val swapped = changed(CameraFacing.FRONT)
        println("前のカメラが小窓: 小窓の中 ${asInset.first} 点・外 ${asInset.second} 点が変わる。主の映像: 小窓の外 ${swapped.second} 点")
        assertTrue(asInset.first > 3_000 && asInset.second == 0, "$asInset")
        assertTrue(swapped.second > 12_000, "$swapped")
        assertNull(FaceDesk.corrected<CameraFacing>(null, null) { it })
        assertEquals(CameraFacing.BACK, FaceDesk.corrected(CameraFacing.BACK, null) { it })
    }

    private class Here(private val failures: MutableList<Throwable>) : FaceScout.Work {
        override fun run(block: () -> Unit) = block()

        override fun close() = Unit

        override fun failed(message: String, cause: Throwable) {
            failures += cause
        }
    }

    /** モデルを開けない・途中で答えなくなったときに、補正だけが消えて、カメラの絵は出続けること。 */
    @Test
    fun 検出が失敗しても配信の絵は止まらず補正だけがなめらかに消える() {
        val image = image("front")
        val texture = FaceLab.load(gl, image)
        val plain = DrawItem.Camera(texture, Geometry.FLIP_Y, SourceShape(720, 1280, followsDevice = false), 0, Frame.FULL, 1f)
        val target = gl.createTarget(720, 1280)
        val shape = EffectSettings(shape = FaceShape(slim = 1f))
        fun picture(compositor: Compositor, desk: FaceDesk, n: Int): Picture {
            val look = desk.plan(shape, FaceLab.COOL, n * 33L)
            val item = if (look == null) plain else desk.put(plain, look, n * 33_333_333L + 1)
            compositor.draw(listOf(item), FaceLab.stage(shape), target, 720, 1280)
            return gl.read(target)
        }
        fun change(a: Picture, b: Picture) = (300 until 900 step 6).flatMap { y -> (100 until 620 step 6).map { x -> a.differs(b, x, y) } }.average()

        // はじめから開けない。開き直しをくり返して、配信の重荷にならないことも見る。
        val failures = mutableListOf<Throwable>()
        var tried = 0
        for (failure in listOf(IllegalStateException("開けない"), UnsatisfiedLinkError("部品が無い"))) {
            val compositor = Compositor(gl)
            val desk = FaceDesk(gl, compositor, openNets = { tried++; throw failure }, work = { Here(failures) })
            val pictures = (0..12).map { picture(compositor, desk, it) }
            assertEquals(0.0, change(pictures.first(), pictures.last()))
            desk.close()
            compositor.close()
        }
        assertEquals(2, tried)
        assertEquals(2, failures.size)

        // 途中で答えなくなる。
        var fail = false
        val tape = FaceTape.open("front")
        val nets = object : FaceNets by tape {
            override fun landmarks(rgb: java.nio.ByteBuffer, points: FloatArray): Float = if (fail) error("答えない") else tape.landmarks(rgb, points)
        }
        val compositor = Compositor(gl)
        val desk = FaceDesk(gl, compositor, openNets = { nets }, work = { Here(failures) })
        val original = picture(compositor, desk, 0)
        var last = original
        for (n in 1..30) last = picture(compositor, desk, n)
        val whole = change(last, original)
        assertTrue(whole > 2, "$whole")
        fail = true
        var worst = 0.0
        for (n in 31..75) {
            val now = picture(compositor, desk, n)
            worst = maxOf(worst, change(now, last))
            last = now
        }
        println("検出が途中で止まる: 補正の強さ %.1f のうち1コマで最大 %.1f 変わり、終わりは元との差 %.2f".format(whole, worst, change(last, original)))
        assertTrue(worst < whole * 0.5, "$worst / $whole")
        assertEquals(0.0, change(last, original))
        assertEquals(3, failures.size)
        desk.close()
        compositor.close()
    }

    /** 1回の失敗であきらめず、数秒おいて1回だけ開き直す。それでもだめなら、止まったと知らせる。 */
    @Test
    fun 検出が失敗したら数秒おいて1回だけ開き直す() {
        val texture = FaceLab.load(gl, image("front"))
        val plain = DrawItem.Camera(texture, Geometry.FLIP_Y, SourceShape(720, 1280, followsDevice = false), 0, Frame.FULL, 1f)
        val shape = EffectSettings(shape = FaceShape(slim = 1f))
        val tape = FaceTape.open("front")

        /** [failures] 回だけ開けない端末で、[seconds] 秒映す。 */
        class Run(failures: Int, seconds: Int) {
            var opened = 0
            var stoppedAt: Int? = null
            var corrected = false

            init {
                val compositor = Compositor(gl)
                val nets = { if (++opened <= failures) error("開けない") else tape }
                val desk = FaceDesk(gl, compositor, openNets = nets, work = { Here(mutableListOf()) })
                for (n in 0 until seconds * 30) {
                    val look = checkNotNull(desk.plan(shape, FaceLab.COOL, n * 33L))
                    corrected = desk.put(plain, look, n * 33_333_333L + 1).face != null
                    if (desk.failed && stoppedAt == null) stoppedAt = n / 30
                    if (n == 30) assertEquals(1, opened, "すぐには開き直さない")
                }
                // 補正を全部切ったら、止まったという知らせも下ろす。
                desk.plan(EffectSettings(), FaceLab.COOL, seconds * 1_000L)
                assertEquals(false, desk.failed)
                desk.close()
                compositor.close()
            }
        }
        val recovered = Run(failures = 1, seconds = 6)
        assertEquals(2, recovered.opened)
        assertNull(recovered.stoppedAt)
        assertTrue(recovered.corrected, "開き直したら、また補正が掛かる")
        val gone = Run(failures = Int.MAX_VALUE, seconds = 20)
        assertEquals(2, gone.opened)
        assertTrue(gone.stoppedAt in 2..5, "${gone.stoppedAt}")
    }

    /** 顔の絵と点に触る部品に、外へ送る・書き残すための命令が入り込んだら気づく。 */
    @Test
    fun 顔に触る部品は送信も保存もしない() {
        val root = File("src/main/kotlin/app/livecaster/media")
        val touching = assertNotNull(File(root, "face").listFiles()).toList() +
            listOf("engine/FaceScout.kt", "engine/FaceDesk.kt", "gl/FacePainter.kt").map { File(root, it) }
        assertTrue(touching.size > 12)
        val forbidden = Regex(
            """java\.net|javax\.net|okhttp|okio|android\.net|android\.content|android\.graphics|java\.io\.File|java\.nio\.file|""" +
                """OutputStream|SharedPreferences|MediaStore|app\.livecaster\.(stream|auth|chat)""",
        )
        for (file in touching) for ((n, line) in file.readLines().withIndex()) {
            assertTrue(!forbidden.containsMatchIn(line), "${file.name}:${n + 1} $line")
        }
        // 顔の点と小さい絵の型は、これらの部品の外へ出ない。渡し先は合成だけ。
        val allowed = touching.map { it.name }.toSet() + "Compositor.kt"
        val types = Regex("""\b(FaceReport|FaceSample|FaceSheet|FaceView|FaceTracker|FaceReader)\b""")
        val outside = File("..").walkTopDown().onEnter { it.name !in setOf("build", "test", "androidTest", ".gradle") }
            .filter { it.extension == "kt" && it.name !in allowed && types.containsMatchIn(it.readText()) }.map { it.name }.toList()
        assertEquals(emptyList(), outside)
    }

    private companion object {
        const val STEP_NS = 66_000_000L
        val STRONG = FaceShape(1f, 1f, 1f, 1f, 1f, 1f, 0.5f, 1f, 1f, 1f, 0.5f, 1f)
        val FULL = EffectSettings(
            smoothing = 0.7f,
            shape = FaceShape(slim = 0.8f, jaw = 0.4f, eyeSize = 0.7f, noseWing = 0.4f),
            skin = SkinCare(brightness = 0.35f, tone = 0.2f, gloss = 0.4f, darkCircle = 0.7f, smileLine = 0.7f),
            makeup = Makeup("rose", 0.8f),
        )
    }
}
