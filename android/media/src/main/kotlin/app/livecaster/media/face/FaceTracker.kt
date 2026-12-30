package app.livecaster.media.face

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/** 肌と唇の色の実測（0〜1）。顔ごとに測るので、肌の色や照明を決めつけない。 */
internal class FaceColors(
    val skin: FloatArray,
    val lip: FloatArray,
    /** 上下の唇の間の線の濃さ。 */
    val mouthLine: Float = 1f,
    /** 目のまわりの肌が見えている割合。絵の左側・右側。 */
    val leftEyeSeen: Float = 1f,
    val rightEyeSeen: Float = 1f,
)

/** 1回の検出で分かった顔1つ。[points] は立てた元の絵の画素（x, y, z の並び）。 */
internal class FaceSample(val trackId: Int, val points: FloatArray, val presence: Float, val colors: FaceColors)

/** 1つのコマを調べた結果。 */
internal class FaceReport(
    val atNs: Long,
    val samples: List<FaceSample>,
    /** 新しい顔を探したときだけ。 */
    val boxes: List<FaceBox>?,
    val source: Any,
)

/** いま描くための顔1つ。座標は顔の中の長さ（[ShapeField] と同じ）。中身は次の [FaceTracker.frame] で書き換わる。 */
internal class FaceView(val id: Int) {
    /** 顔の中心・大きさ（顔の幅）・傾き。立てた元の絵の画素とラジアン。 */
    var cx = 0f
    var cy = 0f
    var size = 1f
    var roll = 0f
    val points = FloatArray(FaceMesh.POINTS * 3)
    lateinit var pose: HeadPose

    /** 効かせてよい割合。見つけたとき・見失ったときに、ゆっくり変わる。 */
    var strength = 0f
    val skin = FloatArray(3)
    val lip = FloatArray(3)

    /** 唇が見えている割合。手などで隠れると 0 へ。 */
    var lipVisible = 1f

    /** 前髪などに隠れていない割合。絵の左側・右側。 */
    val eyeVisible = floatArrayOf(1f, 1f)

    fun localX(x: Float, y: Float) = ((x - cx) * cos(roll) + (y - cy) * sin(roll)) / size

    fun localY(x: Float, y: Float) = (-(x - cx) * sin(roll) + (y - cy) * cos(roll)) / size

    fun viewX(x: Float, y: Float) = cx + (x * cos(roll) - y * sin(roll)) * size

    fun viewY(x: Float, y: Float) = cy + (x * sin(roll) + y * cos(roll)) * size
}

/**
 * 毎秒15回ほどの検出を、毎コマの顔の位置に直す。
 *
 * 頭ごと動くぶん（位置・大きさ・傾き）と、表情で変わる形を分けて持つ。頭の動きは、検出が届くまでの遅れぶんを先へ延ばし、
 * 形は少し遅れてよいのでなめらかさを優先する。GL のスレッドだけから使う。
 */
internal class FaceTracker {
    private class Track(val id: Int) {
        val view = FaceView(id)
        val rigid = OneEuro(4, RIGID_CUTOFF_HZ, RIGID_BETA, speedCutoffHz = 15f)
        val shape = OneEuro(FaceMesh.POINTS * 3, SHAPE_CUTOFF_HZ, SHAPE_BETA)
        val raw = FloatArray(FaceMesh.POINTS * 3)
        var measuredNs = 0L

        /** 位置を割る長さ（はじめて見たときの顔の幅）。毎回の大きさで割ると、大きさの揺れが位置に移る。 */
        var unit = 1f

        /** 頭を傾けて ±180° をまたいでも続くようにする。 */
        var turns = 0f
        var shownNs = 0L
        var lost = false
        var lipBase: FloatArray? = null
        var lipTarget = 1f
        var fresh = true

        /** いま出している位置・大きさ・傾きと、新しい検出との食い違いの残り。 */
        val shown = FloatArray(4)
        val jump = FloatArray(4)
        var corrected = false
    }

    private val tracks = ArrayList<Track>()
    private var nextId = 1

    /** 新しく見つかって、まだ点を取っていない顔。 */
    var candidates: List<Roi> = emptyList()
        private set

    val count: Int get() = tracks.count { !it.lost }

    /** どれかの顔が速く動いているか（1秒に顔の幅の半分より速く）。 */
    val hurried: Boolean get() = tracks.any { !it.lost && hypot(it.rigid.speed[0], it.rigid.speed[1]) > 0.5f }

    /** 次に点を取る場所。見えている顔、新しい顔の順。負の番号は新しい顔。 */
    fun requests(limit: Int): List<Pair<Int, Roi>> {
        val known = tracks.filter { !it.lost }.map { it.id to Roi.around(it.raw) }
        val fresh = candidates.mapIndexed { i, roi -> -(i + 1) to roi }
        return (known + fresh).take(limit)
    }

    fun accept(report: FaceReport) {
        candidates = emptyList()
        for (sample in report.samples) {
            val track = tracks.firstOrNull { it.id == sample.trackId }
            if (sample.presence < MIN_PRESENCE || !looksRight(sample.points)) {
                track?.lost = true
                continue
            }
            val roi = Roi.around(sample.points)
            // 2つの追跡が同じ顔に寄ったら、先にあった方だけを残す。
            val twin = tracks.firstOrNull { it !== track && !it.lost && FaceBoxes.sameFace(roi, Roi.around(it.raw)) }
            when {
                track == null && twin != null -> Unit
                twin != null && twin.id < checkNotNull(track).id -> track.lost = true
                else -> update(track ?: revive(roi) ?: Track(nextId++).also { tracks += it }, sample, report.atNs)
            }
        }
        report.boxes?.let { boxes ->
            candidates = boxes.map { it.roi }.filter { roi ->
                tracks.none { !it.lost && FaceBoxes.sameFace(roi, Roi.around(it.raw)) }
            }
        }
    }

    /** 見失ってすぐ同じ所に出た顔は、同じ人として続ける。消えかけた効果が一度消えてから付き直さないように。 */
    private fun revive(roi: Roi): Track? =
        tracks.firstOrNull { it.lost && FaceBoxes.sameFace(roi, Roi.around(it.raw)) }?.also {
            it.lost = false
            it.rigid.reset()
            it.shape.reset()
        }

    /** 点の並びが顔の形をしているか。手で隠れたときなどに、点だけがつぶれて返ることがある。 */
    private fun looksRight(points: FloatArray): Boolean {
        val pose = HeadPose.fit(points)
        if (!(pose.scale > 0f)) return false
        var sum = 0f
        val mesh = FaceMesh.shared.shape
        for (i in FacePoint.RIGID) {
            val x = mesh[i * 3]
            val y = mesh[i * 3 + 1]
            val z = mesh[i * 3 + 2]
            val d = hypot(points[i * 3] - pose.mapX(x, y, z), points[i * 3 + 1] - pose.mapY(x, y, z)) / pose.scale
            sum += d * d
        }
        return sqrt(sum / FacePoint.RIGID.size) < MAX_MISFIT_CM
    }

    private fun update(track: Track, sample: FaceSample, atNs: Long) {
        val dt = if (track.measuredNs == 0L) 0f else (atNs - track.measuredNs) / 1e9f
        if (dt > MAX_GAP_SEC) {
            track.rigid.reset()
            track.shape.reset()
        }
        track.measuredNs = atNs
        sample.points.copyInto(track.raw)
        val pose = HeadPose.fit(sample.points)
        val size = pose.scale * FACE_WIDTH_CM
        var roll = Math.toRadians(pose.rollDeg.toDouble()).toFloat()
        val before = track.turns
        roll += (Math.round((before - roll) / TURN)) * TURN
        track.turns = roll
        if (track.fresh) track.unit = size
        // 動きを顔の大きさで割って、近くても遠くても同じ効き方にする。
        track.rigid.next(floatArrayOf(pose.tx / track.unit, pose.ty / track.unit, ln(size), roll), dt)
        val c = cos(roll) / size
        val s = sin(roll) / size
        val local = FloatArray(FaceMesh.POINTS * 3)
        for (i in 0 until FaceMesh.POINTS) {
            val x = sample.points[i * 3] - pose.tx
            val y = sample.points[i * 3 + 1] - pose.ty
            local[i * 3] = x * c + y * s
            local[i * 3 + 1] = -x * s + y * c
            local[i * 3 + 2] = (sample.points[i * 3 + 2] - pose.tz) / size
        }
        track.shape.next(local, dt)
        track.corrected = true
        noteColors(track, sample.colors, dt)
    }

    private fun noteColors(track: Track, colors: FaceColors, dt: Float) {
        val view = track.view
        val slow = if (track.fresh) 1f else 1f - exp(-dt / COLOR_SEC)
        for (k in 0..2) view.skin[k] += slow * (colors.skin[k] - view.skin[k])

        // 肌と比べた唇の色が、ふだんから急に変わったら、手やマイクで隠れている。
        val now = FloatArray(2) { ratio(colors.lip, it) - ratio(colors.skin, it) }
        val base = track.lipBase ?: now.copyOf().also { track.lipBase = it }
        val change = hypot(now[0] - base[0], now[1] - base[1])
        track.lipTarget = (1f - smoothStep(0.045f, 0.085f, change)) * smoothStep(0.03f, 0.10f, colors.mouthLine)
        val learn = slow * track.lipTarget
        for (k in 0..1) base[k] += learn * (now[k] - base[k])
        val seen = if (track.fresh) 1f else slow * track.lipTarget
        val eyes = if (track.fresh) 1f else 1f - exp(-dt / 0.2f)
        view.eyeVisible[0] += eyes * (smoothStep(0.35f, 0.75f, colors.leftEyeSeen) - view.eyeVisible[0])
        view.eyeVisible[1] += eyes * (smoothStep(0.35f, 0.75f, colors.rightEyeSeen) - view.eyeVisible[1])
        for (k in 0..2) view.lip[k] += seen * (colors.lip[k] - view.lip[k])
        track.fresh = false
    }

    private fun ratio(c: FloatArray, k: Int): Float = c[k * 2] / max(0.05f, c[0] + c[1] + c[2])

    /** [atNs] のコマに描く顔。大きい顔から順。 */
    fun frame(atNs: Long): List<FaceView> {
        val out = ArrayList<FaceView>()
        val gone = ArrayList<Track>()
        for (track in tracks) {
            val view = track.view
            val passed = if (track.shownNs == 0L) 0f else ((atNs - track.shownNs) / 1e9f).coerceIn(0f, 0.2f)
            track.shownNs = atNs
            val age = (atNs - track.measuredNs) / 1e9f
            val stale = track.lost || age > MAX_GAP_SEC
            view.strength = if (stale) view.strength - passed / FADE_OUT_SEC else view.strength + passed / FADE_IN_SEC
            view.strength = view.strength.coerceIn(0f, 1f)
            if (stale && view.strength == 0f) {
                gone += track
                continue
            }
            view.lipVisible += (1f - exp(-passed / 0.08f)) * (track.lipTarget - view.lipVisible)
            // 止まる・向きを変えるときに行き過ぎないよう、先へ延ばすのは短い時間だけ。
            val ahead = min(age, MAX_AHEAD_SEC).coerceAtLeast(0f)
            val r = track.rigid
            fun at(i: Int): Float {
                val speed = r.speed[i]
                // 揺れを速さと取り違えて延ばさない。ゆっくりのうちは延ばさず、はっきり動いたら延ばす。
                return r.value[i] + speed * ahead * smoothStep(0.02f, 0.15f, abs(speed))
            }
            // 新しい検出のたびに位置が跳ばないよう、食い違いは数コマに分けて詰める。
            for (i in 0..3) {
                val to = at(i)
                if (track.corrected) track.jump[i] = if (view.strength == 0f || passed == 0f) 0f else track.shown[i] + r.speed[i] * passed - to
                track.jump[i] *= exp(-passed / CATCH_UP_SEC)
                track.shown[i] = to + track.jump[i]
            }
            track.corrected = false
            view.size = exp(track.shown[2])
            view.cx = track.shown[0] * track.unit
            view.cy = track.shown[1] * track.unit
            view.roll = track.shown[3]
            val blend = if (view.strength == 0f || passed == 0f) 1f else 1f - exp(-passed / SHAPE_FOLLOW_SEC)
            for (i in view.points.indices) view.points[i] += blend * (track.shape.value[i] - view.points[i])
            view.pose = HeadPose.fit(view.points)
            out += view
        }
        tracks -= gone.toSet()
        out.sortByDescending { it.size }
        return out
    }

    fun clear() {
        tracks.clear()
        candidates = emptyList()
    }

    companion object {
        /** 標準の顔の幅。 */
        const val FACE_WIDTH_CM = 15.4f
        private const val MIN_PRESENCE = 0.5f
        private const val MAX_MISFIT_CM = 2.2f
        private const val RIGID_CUTOFF_HZ = 1.5f
        private const val RIGID_BETA = 90f
        private const val SHAPE_CUTOFF_HZ = 1.6f
        private const val SHAPE_BETA = 40f
        private const val MAX_GAP_SEC = 0.35f
        private const val MAX_AHEAD_SEC = 0.12f
        private const val FADE_IN_SEC = 0.25f
        private const val FADE_OUT_SEC = 0.25f
        private const val CATCH_UP_SEC = 0.03f
        private const val COLOR_SEC = 0.8f
        private const val SHAPE_FOLLOW_SEC = 0.03f
        private const val TURN = (2 * Math.PI).toFloat()
    }
}
