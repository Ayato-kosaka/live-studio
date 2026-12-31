package app.livecaster.media.face

import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.FacePart
import app.livecaster.core.control.allows
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FaceShape
import app.livecaster.core.scene.Makeup
import app.livecaster.media.face.ShapeField.Grid
import org.junit.Test
import java.util.Random
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 顔の点から先の計算。標準の顔（立体）を回して写した点を使うので、正しい答えが分かっている。 */
class FaceMathTest {
    private val mesh = FaceMesh.shared

    /** 標準の顔を、決めた向き・場所・大きさで写した点。 */
    private fun project(yaw: Float, pitch: Float, roll: Float, cx: Float, cy: Float, width: Float): FloatArray {
        val a = Math.toRadians(yaw.toDouble())
        val b = Math.toRadians(pitch.toDouble())
        val c = Math.toRadians(roll.toDouble())
        val k = width / FACE_CM
        return FloatArray(FaceMesh.POINTS * 3).also { out ->
            for (i in 0 until FaceMesh.POINTS) {
                // 瞳の点は標準の顔に無いので、目頭と目尻の間で代える。
                val from = if (i < FaceMesh.MESH_POINTS) i else if (i < 473) 159 else 386
                val x0 = mesh.shape[from * 3].toDouble()
                val y0 = -mesh.shape[from * 3 + 1].toDouble()
                val z0 = -mesh.shape[from * 3 + 2].toDouble()
                val x1 = x0 * cos(a) + z0 * sin(a)
                val z1 = -x0 * sin(a) + z0 * cos(a)
                val y2 = y0 * cos(b) - z1 * sin(b)
                val z2 = y0 * sin(b) + z1 * cos(b)
                out[i * 3] = (cx + k * (x1 * cos(c) - y2 * sin(c))).toFloat()
                out[i * 3 + 1] = (cy + k * (x1 * sin(c) + y2 * cos(c))).toFloat()
                out[i * 3 + 2] = (k * z2).toFloat()
            }
        }
    }

    private fun view(points: FloatArray): FaceView {
        val tracker = FaceTracker()
        for (i in 0..20) {
            tracker.accept(report(tracker, i * 66_000_000L, points))
            tracker.frame(i * 66_000_000L)
        }
        return tracker.frame(21 * 66_000_000L).single()
    }

    private val colors = FaceColors(floatArrayOf(0.8f, 0.6f, 0.5f), floatArrayOf(0.7f, 0.4f, 0.4f))

    private fun report(tracker: FaceTracker, atNs: Long, points: FloatArray): FaceReport {
        val id = tracker.requests(1).firstOrNull()?.first ?: -1
        return FaceReport(atNs, listOf(FaceSample(id, points, 1f, colors)), null, "camera")
    }

    @Test
    fun 頭の向きを正しく読む() {
        for (yaw in listOf(-40f, -15f, 0f, 25f, 45f)) for (pitch in listOf(-15f, 0f, 15f)) {
            val pose = HeadPose.fit(project(yaw, pitch, 0f, 360f, 640f, 300f))
            assertEquals(-yaw, pose.yawDeg, 3f)
        }
    }

    @Test
    fun どの向きでどの項目を最大にしても絵が折り重ならない() {
        val field = FloatArray(Grid.POINTS * 2)
        val shapes = listOf(
            FaceShape(slim = 1f),
            FaceShape(1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f),
            FaceShape(1f, -1f, 1f, 1f, -1f, 1f, -1f, -1f, 1f, 1f, -1f, 1f),
            FaceShape(eyeSize = 1f, eyeDistance = -1f, noseBridge = 1f),
        )
        for (yaw in listOf(-60f, -30f, 0f, 20f, 45f)) for (pitch in listOf(-20f, 0f, 20f)) for (shape in shapes) {
            val face = view(project(yaw, pitch, 10f, 360f, 640f, 300f))
            ShapeField().compute(shape, face.points, face.pose, field)
            for (r in 0 until Grid.ROWS - 1) for (c in 0 until Grid.COLUMNS - 1) {
                val a = r * Grid.COLUMNS + c
                val b = a + 1
                val d = a + Grid.COLUMNS
                val w = Grid.x(b) - Grid.x(a)
                val h = Grid.y(d) - Grid.y(a)
                val area = (1 + (field[b * 2] - field[a * 2]) / w) * (1 + (field[d * 2 + 1] - field[a * 2 + 1]) / h) -
                    (field[d * 2] - field[a * 2]) / h * (field[b * 2 + 1] - field[a * 2 + 1]) / w
                assertTrue(area > 0.1f, "yaw=$yaw pitch=$pitch $shape: $area")
            }
        }
    }

    @Test
    fun 目は大きく小鼻は細くなり切れば何もしない() {
        val face = view(project(0f, 0f, 0f, 360f, 640f, 300f))
        val field = ShapeField()
        val out = FloatArray(Grid.POINTS * 2)
        assertTrue(!field.compute(FaceShape(), face.points, face.pose, out) && out.all { it == 0f })

        fun width(shape: FaceShape, a: Int, b: Int, axis: Int): Float {
            field.compute(shape, face.points, face.pose, out)
            val p = FloatArray(2)
            val q = FloatArray(2)
            field.forward(face.points[a * 3], face.points[a * 3 + 1], p)
            field.forward(face.points[b * 3], face.points[b * 3 + 1], q)
            return abs(p[axis] - q[axis]) / abs(face.points[a * 3 + axis] - face.points[b * 3 + axis])
        }
        val eyeWide = width(FaceShape(eyeSize = 1f), 33, 133, 0)
        val eyeTall = width(FaceShape(eyeSize = 1f), 159, 145, 1)
        val nose = width(FaceShape(noseWing = 1f), 129, 358, 0)
        println("目100: 幅 %.2f倍 高さ %.2f倍 / 小鼻100: %.2f倍".format(eyeWide, eyeTall, nose))
        assertTrue(eyeWide in 1.12f..1.30f && eyeTall in 1.18f..1.45f, "$eyeWide $eyeTall")
        assertTrue(nose in 0.72f..0.90f, "$nose")
    }

    /** 毎秒15回・66ミリ秒遅れの検出に、点ごとの雑音を足して追わせる。 */
    private fun follow(move: (Double) -> DoubleArray): Pair<Double, Double> {
        val random = Random(3)
        val tracker = FaceTracker()
        val waiting = ArrayDeque<Pair<Int, FloatArray>>()
        var last: DoubleArray? = null
        val off = ArrayList<Double>()
        val shake = ArrayList<Double>()
        fun truth(frame: Int) = move(frame / 30.0).let { project(0f, 0f, it[2].toFloat(), 360f + it[0].toFloat(), 640f + it[1].toFloat(), 300f) }
        for (frame in 0 until 150) {
            if (frame % 2 == 0) waiting += frame to truth(frame).also { for (i in it.indices) it[i] += random.nextGaussian().toFloat() * 0.6f }
            if (waiting.isNotEmpty() && frame - waiting.first().first >= 2) {
                val (at, points) = waiting.removeFirst()
                tracker.accept(report(tracker, at * 33_333_333L, points))
            }
            val face = tracker.frame(frame * 33_333_333L).firstOrNull() ?: continue
            if (frame < 60) continue
            val real = truth(frame)
            val error = DoubleArray(FaceMesh.MESH_POINTS * 2) {
                val i = it / 2
                val x = face.points[i * 3]
                val y = face.points[i * 3 + 1]
                (if (it % 2 == 0) face.viewX(x, y) - real[i * 3] else face.viewY(x, y) - real[i * 3 + 1]).toDouble()
            }
            fun mean(e: DoubleArray) = (0 until FaceMesh.MESH_POINTS).map { hypot(e[it * 2], e[it * 2 + 1]) }.average()
            off += mean(error)
            last?.let { l -> shake += mean(DoubleArray(error.size) { error[it] - l[it] }) }
            last = error
        }
        return off.average() to shake.average()
    }

    @Test
    fun 止まった顔では揺れず動く顔からは離れない() {
        val still = follow { doubleArrayOf(0.0, 0.0, 0.0) }
        val slow = follow { t -> doubleArrayOf(40 * sin(t * 1.5), 15 * sin(t * 1.1), 4 * sin(t * 1.2)) }
        val normal = follow { t -> doubleArrayOf(90 * sin(t * 3), 30 * sin(t * 2.3), 8 * sin(t * 2.5)) }
        println("追跡（顔幅300画素、ずれ・コマ間の揺れ）静止 $still ゆっくり $slow ふつう $normal")
        assertTrue(still.first < 0.6 && still.second < 0.2, "$still")
        assertTrue(slow.first < 2.5 && slow.second < 1.0, "$slow")
        assertTrue(normal.first < 8.0 && normal.second < 3.5, "$normal")
    }

    @Test
    fun 雑音は減り動きは追う平滑化() {
        val filter = OneEuro(1, 1.2f, 14f)
        val random = Random(1)
        val noise = (0 until 200).map { filter.next(floatArrayOf(random.nextGaussian().toFloat() * 0.002f), 0.066f); filter.value[0] }
        assertTrue(noise.drop(50).maxOf(::abs) < 0.0045f)
        repeat(6) { filter.next(floatArrayOf(1f), 0.066f) }
        assertTrue(filter.value[0] > 0.95f)
    }

    @Test
    fun 検出の答えから顔の場所を出し重なりを1つにまとめる() {
        val boxes = FloatArray(FaceNets.BOXES * FaceNets.BOX_VALUES)
        val scores = FloatArray(FaceNets.BOXES) { -100f }
        assertTrue(FaceBoxes.decode(boxes, scores, Roi.whole(720, 1280), 3).isEmpty())
        // 1つめの網は 16x16。真ん中あたりの、同じ場所の2つの答え。
        for (i in listOf(8 * 16 * 2 + 16, 8 * 16 * 2 + 17)) {
            scores[i] = 4f
            boxes[i * 16 + 2] = 40f
            boxes[i * 16 + 3] = 40f
            // 右目・左目を水平に。
            boxes[i * 16 + 4] = -8f
            boxes[i * 16 + 6] = 8f
        }
        val found = FaceBoxes.decode(boxes, scores, Roi.whole(720, 1280), 3).single()
        assertEquals(0f, found.roi.angle, 0.01f)
        assertTrue(found.roi.size > 300f && abs(found.roi.cx - 360f) < 60f, "$found")
        assertTrue(FaceBoxes.sameFace(found.roi, found.roi))
    }

    @Test
    fun 頭を真横まで傾けても傾きが続く() {
        val tracker = FaceTracker()
        var last = 0f
        for (i in 0..60) {
            val angle = i * 6f
            tracker.accept(report(tracker, i * 66_000_000L, project(0f, 0f, angle, 360f, 640f, 300f)))
            val roll = tracker.frame(i * 66_000_000L).single().roll
            assertTrue(abs(roll - last) < 0.6f, "$i: $last → $roll")
            last = roll
        }
        assertTrue(abs(last - 2 * PI) < 0.6, "$last")
    }

    @Test
    fun 熱くなると飾りとメイクと肌と形の順に消え冷えると逆の順に戻る() {
        val settings = EffectSettings(smoothing = 1f, shape = FaceShape(slim = 1f), makeup = Makeup("rose", 1f), accessory = "cat")
        val budget = FaceBudget()
        val seen = ArrayList<String>()
        fun note(look: FaceLook?) {
            val state = buildString {
                if (look?.accessory != null) append('飾')
                if (look?.makeup != null) append('粧')
                if (look?.hasSkin == true) append('肌')
                if (look != null && look.shape.slim > 0) append('形')
            }
            if (seen.lastOrNull() != state) seen += state
        }
        val hot = FaceLab.quality(ThermalLevel.CRITICAL, BeautyCap.OFF)
        var now = 0L
        note(budget.next(settings, FaceLab.COOL, now))
        repeat(60) { now += 100; note(budget.next(settings, hot, now)) }
        repeat(60) { now += 100; note(budget.next(settings, FaceLab.COOL, now)) }
        assertEquals(listOf("飾粧肌形", "粧肌形", "肌形", "形", "", "形", "肌形", "粧肌形", "飾粧肌形"), seen)
        assertEquals(listOf(FacePart.SKIN, FacePart.SHAPE), FacePart.entries.filter(FaceLab.quality(ThermalLevel.NORMAL, BeautyCap.LIGHT)::allows))
    }

    @Test
    fun 顔に関わる項目が無ければ顔を探さない() {
        val budget = FaceBudget()
        assertNull(budget.next(EffectSettings(brightness = 1f, warmth = 1f), FaceLab.COOL, 0))
        assertNull(budget.next(EffectSettings(makeup = Makeup("知らない組み合わせ")), FaceLab.COOL, 0))
        assertEquals(15, assertNotNull(budget.next(EffectSettings(smoothing = 0.1f), FaceLab.COOL, 0)).lookupsPerSec)
    }

    @Test
    fun 用意した組み合わせの数と名前() {
        assertEquals(8, MakeupLooks.all.map { it.id }.toSet().size)
        assertEquals(10, ColorFilters.all.map { it.id }.toSet().size)
        assertEquals(3, Accessories.all.map { it.id }.toSet().size)
        // 色の表は、灰色の順番を逆にしない。
        for (filter in ColorFilters.all) {
            val ramp = (0..32).map { filter.apply(it / 32f, it / 32f, it / 32f).let { c -> 0.2126f * c[0] + 0.7152f * c[1] + 0.0722f * c[2] } }
            assertTrue(ramp.zipWithNext().all { (a, b) -> b >= a - 1e-4f }, filter.label)
        }
    }

    private companion object {
        const val FACE_CM = 14f
    }
}
