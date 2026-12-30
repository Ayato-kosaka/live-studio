package app.livecaster.media.face

import app.livecaster.core.scene.FaceShape
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tanh

/**
 * 顔の形の補正を「出す所 → 元の絵のどこを見るか」のずれの面にする。
 *
 * 輪郭・目・鼻・口の点に行き先を決め、間は、狭い範囲だけに効くなめらかな関数（Wendland）で全部の点を同時に満たすように
 * つなぐ。1か所ずつ丸く押し引きすると、強くしたときに境目と背景がゆがむため。輪郭の外側には動かさない点の輪を置き、
 * 背景は輪郭のすぐ外だけで帳尻を合わせる。
 *
 * 座標は顔の中の長さ（顔の幅が 1、傾きを戻したあと。x は右、y は下）。
 */
internal class ShapeField {
    private val xs = FloatArray(MAX_CONTROLS)
    private val ys = FloatArray(MAX_CONTROLS)
    private val vx = FloatArray(MAX_CONTROLS)
    private val vy = FloatArray(MAX_CONTROLS)
    private var count = 0
    private val matrix = FloatArray(MAX_CONTROLS * MAX_CONTROLS)

    /**
     * [out] に、[Grid] の点ごとのずれ（x, y）を書く。
     * @param local 顔の中の座標の点（x, y, z）。[pose] はそれに合わせた頭の向き。
     * @param others ほかの顔の中心（x, y）、その顔の幅を 1 とした自分の大きさ、効かせている割合。
     * @return 動かすものがあったか。無ければ [out] は 0。
     */
    fun compute(shape: FaceShape, local: FloatArray, pose: HeadPose, out: FloatArray, others: List<FloatArray> = emptyList()): Boolean {
        out.fill(0f)
        // 横を向くほど点の位置があいまいになるので、弱めていく。
        val turned = kotlin.math.abs(pose.yawDeg)
        val k = 1f - smoothStep(38f, 68f, turned)
        if (shape.isNeutral || k <= 0f) return false
        place(shape, local, pose, k, others)
        if (!solve()) return false
        evaluate(out)
        // 点が近すぎて行き先がぶつかると、絵が折り重なる。そうなる手前まで、全体を弱める。
        val tightest = tightest(out)
        if (tightest < MIN_AREA) {
            val keep = ((1 - MIN_AREA) / (1 - tightest)).coerceIn(0f, 1f)
            for (i in out.indices) out[i] *= keep
            for (i in 0 until count) {
                vx[i] *= keep
                vy[i] *= keep
            }
        }
        return true
    }

    /** 升目1つぶんの元の絵の広さの、いちばん小さい値。1 なら動いていない。0 以下は折り重なり。 */
    private fun tightest(field: FloatArray): Float {
        var least = 1f
        for (r in 0 until Grid.ROWS - 1) for (c in 0 until Grid.COLUMNS - 1) {
            val a = r * Grid.COLUMNS + c
            val b = a + 1
            val d = a + Grid.COLUMNS
            val w = Grid.x(b) - Grid.x(a)
            val h = Grid.y(d) - Grid.y(a)
            val xx = 1 + (field[b * 2] - field[a * 2]) / w
            val yx = (field[b * 2 + 1] - field[a * 2 + 1]) / w
            val xy = (field[d * 2] - field[a * 2]) / h
            val yy = 1 + (field[d * 2 + 1] - field[a * 2 + 1]) / h
            least = kotlin.math.min(least, xx * yy - xy * yx)
        }
        return least
    }

    private fun evaluate(out: FloatArray) {
        for (i in 0 until Grid.POINTS) {
            val x = Grid.x(i)
            val y = Grid.y(i)
            var dx = 0f
            var dy = 0f
            for (c in 0 until count) {
                val w = kernel(x - xs[c], y - ys[c])
                if (w == 0f) continue
                dx += w * vx[c]
                dy += w * vy[c]
            }
            val fade = Grid.fade(i)
            out[i * 2] = dx * fade
            out[i * 2 + 1] = dy * fade
        }
    }

    /** 動かした先（[compute] のすぐあと）。飾りを、補正した顔に合わせて置くのに使う。元の位置から、出す位置を探す。 */
    fun forward(x: Float, y: Float, out: FloatArray) {
        var px = x
        var py = y
        repeat(4) {
            var dx = 0f
            var dy = 0f
            for (c in 0 until count) {
                val w = kernel(px - xs[c], py - ys[c])
                dx += w * vx[c]
                dy += w * vy[c]
            }
            px = x - dx
            py = y - dy
        }
        out[0] = px
        out[1] = py
    }

    private fun control(x: Float, y: Float, dx: Float = 0f, dy: Float = 0f) {
        // 出す側から元を引くので、行き先に置いて、逆向きのずれを持たせる。
        xs[count] = x + dx
        ys[count] = y + dy
        vx[count] = -dx
        vy[count] = -dy
        count++
    }

    private fun place(s: FaceShape, p: FloatArray, pose: HeadPose, k: Float, others: List<FloatArray>) {
        count = 0
        val r = pose.rotation
        // 頭の横・縦の軸を絵の上に写したもの。横を向くと、横の動きがそのぶん短く写る。
        val ax = r[0]
        val ay = r[3]
        val az = r[6]
        val bx = r[1]
        val by = r[4]
        val bz = r[7]
        fun cm(i: Int, u: Float, v: Float, w: Float) =
            ((p[i * 3] - pose.tx) * u + (p[i * 3 + 1] - pose.ty) * v + (p[i * 3 + 2] - pose.tz) * w) / pose.scale

        /** 目の高さが 0、あごが 1、額の上が約 -0.47。 */
        fun height(i: Int) = (cm(i, bx, by, bz) + EYE_CM) / FACE_CM

        fun move(i: Int, across: Float, down: Float) =
            control(p[i * 3], p[i * 3 + 1], (across * ax + down * bx) * k, (across * ay + down * by) * k)

        /**
         * 斜めを向いたとき、向こう側の輪郭は目尻と口角のすぐ外にある。同じだけ押すと、そこだけくぼむので、
         * 絵の上に残っている間の広さに合わせて弱める。
         */
        fun room(contour: Int, feature: Int): Float {
            val sign = if (cm(contour, ax, ay, az) < 0) -1f else 1f
            val real = sign * (cm(contour, ax, ay, az) - cm(feature, ax, ay, az)) * pose.scale
            val shown = sign * (p[contour * 3] - p[feature * 3])
            return smoothStep(0.10f, 0.85f, shown / max(real, 0.02f))
        }
        val rightRoom = kotlin.math.min(room(127, 33), room(58, 61))
        val leftRoom = kotlin.math.min(room(356, 263), room(288, 291))

        /**
         * 横だけを細くすると、顔が縦に長く見えて小さくならない。鼻の下からあご先までを、口ごと短くする。
         */
        fun lift(t: Float) = -SLIM_UP * s.slim * smoothStep(0.30f, 1.02f, t)

        // --- 輪郭
        for (i in FacePoint.OVAL) {
            val t = height(i)
            val side = cm(i, ax, ay, az) * pose.scale
            // 横の動きは1本の曲線に足し合わせてから頭打ちにする。別々に押すと、強くしたときに輪郭が波打つ。
            val narrow = SLIM * s.slim * slimProfile(t) + JAW * s.jaw * bump(t, 0.60f, 0.46f) +
                CHEEKBONE * s.cheekbone * bump(t, 0.25f, 0.44f) +
                // 短くするときは先を丸く、長くするときは先を細く。
                (if (s.chin < 0) -0.09f * s.chin else -0.04f * s.chin) * bump(t, 0.90f, 0.34f)
            var kept = kotlin.math.abs(side) * (1 - softLimit(narrow, MAX_NARROW))
            // こめかみは目尻に近い。目尻との間が半分より狭くなると、そこだけ絵が詰まる。
            val eye = kotlin.math.abs(cm(if (side < 0) FacePoint.RIGHT_EYE_OUTER else FacePoint.LEFT_EYE_OUTER, ax, ay, az)) * pose.scale
            val room = eye + 0.62f * (kotlin.math.abs(side) - eye)
            kept = max(kept, room + (kept - room) * smoothStep(0.10f, 0.42f, kotlin.math.abs(t)))
            val across = (kept - kotlin.math.abs(side)) * if (side < 0) -rightRoom else leftRoom
            var down = lift(t)
            down -= CHIN * s.chin * smoothStep(0.62f, 1f, t)
            down += FOREHEAD * s.forehead * smoothStep(-0.05f, -0.42f, t)
            move(i, across, down)
        }
        // --- 輪郭の外。動かさない輪と、その手前で動きを半分にする輪。
        // 半分の輪が無いと、こめかみの外の髪が輪郭より大きく引き込まれて、頭の形が波打つ。
        val cx = pose.tx
        val cy = pose.ty
        for (n in FacePoint.OVAL.indices step 2) {
            val i = FacePoint.OVAL[n]
            val dx = p[i * 3] - cx
            val dy = p[i * 3 + 1] - cy
            val length = max(hypot(dx, dy), 0.2f)
            val away = clearance(p[i * 3], p[i * 3 + 1], dx / length, dy / length, others)
            control(p[i * 3] + dx / length * away, p[i * 3 + 1] + dy / length * away)
            val half = away * HALF_WAY
            // 輪郭の点は、出す側から見た向きで持っている。
            control(p[i * 3] + dx / length * half, p[i * 3 + 1] + dy / length * half, -vx[n] * HALF, -vy[n] * HALF)
        }
        // --- 目
        for ((eye, outward) in EYES) {
            var ex = 0f
            var ey = 0f
            for (i in eye) {
                ex += p[i * 3] / eye.size
                ey += p[i * 3 + 1] / eye.size
            }
            val gx = EYE_WIDE * s.eyeSize
            val gy = EYE_TALL * s.eyeSize
            val turn = EYE_TILT * s.eyeTilt * -outward
            val shift = (EYE_APART * s.eyeDistance - 0.012f * s.slim) * outward
            fun place(x: Float, y: Float, weight: Float) {
                val dx = x - ex
                val dy = y - ey
                val sx = dx * (1 + gx * weight)
                val sy = dy * (1 + gy * weight)
                val c = cos(turn * weight)
                val n = sin(turn * weight)
                val tx = sx * c - sy * n + shift * ax
                val ty = sx * n + sy * c + shift * ay
                control(x, y, (tx - dx) * k, (ty - dy) * k)
            }
            for (i in eye) place(p[i * 3], p[i * 3 + 1], 1f)
            place(ex, ey, 1f)
        }
        for (i in FacePoint.RIGHT_BROW) move(i, -EYE_APART * s.eyeDistance, 0f)
        for (i in FacePoint.LEFT_BROW) move(i, EYE_APART * s.eyeDistance, 0f)
        for (i in UNDER_EYES) move(i, 0f, 0f)

        // --- 鼻
        val noseSide = { i: Int -> cm(i, ax, ay, az) * pose.scale }
        for (i in FacePoint.RIGHT_WING + FacePoint.LEFT_WING) move(i, -noseSide(i) * (NOSE_WING * s.noseWing + SLIM_INNER * s.slim), lift(height(i)))
        for (i in FacePoint.RIGHT_BRIDGE + FacePoint.LEFT_BRIDGE) move(i, -noseSide(i) * NOSE_BRIDGE * s.noseBridge, 0f)
        for (i in FacePoint.MID_LINE) move(i, 0f, lift(height(i)))

        // --- 口
        var mx = 0f
        var my = 0f
        for (i in FacePoint.LIPS) {
            mx += p[i * 3] / FacePoint.LIPS.size
            my += p[i * 3 + 1] / FacePoint.LIPS.size
        }
        // 輪郭だけを細くすると口が大きく見えるので、少し合わせる。
        val grow = MOUTH * s.mouthSize - SLIM_INNER * s.slim
        for (i in FacePoint.LIPS) {
            val edge = when (i) {
                FacePoint.RIGHT_MOUTH, FacePoint.LEFT_MOUTH -> 1f
                40, 91, 270, 321 -> 0.35f
                else -> 0f
            }
            val side = if (noseSide(i) < 0) -1f else 1f
            val corner = MOUTH_CORNER * s.mouthCorner * edge
            val rise = lift(height(i))
            val dx = (p[i * 3] - mx) * grow + corner * (side * 0.45f * ax - bx) + rise * bx
            val dy = (p[i * 3 + 1] - my) * grow + corner * (side * 0.45f * ay - by) + rise * by
            control(p[i * 3], p[i * 3 + 1], dx * k, dy * k)
        }
    }

    /**
     * 輪郭の1点から外へ、動かしてよい長さ。となりの顔に近い側では、2人の境目の手前までにする。
     * 境目まで動かすと、間にある髪が両側へ引かれてとがる。
     */
    private fun clearance(x: Float, y: Float, dx: Float, dy: Float, others: List<FloatArray>): Float {
        var away = RING
        for ((ox, oy, scale, strength) in others) {
            // 0 より大きければ、境目を越えている。
            fun over(t: Float) = hypot(x + dx * t, y + dy * t) - hypot(x + dx * t - ox, y + dy * t - oy) * scale + NEAR_BORDER
            var t = MIN_RING
            var last = over(t)
            while (last < 0f && t < RING) {
                val next = over(t + STEP)
                // 刻みの間は比で割り出す。刻みのままだと、2人が動くたびに輪が跳ぶ。
                t += if (next > 0f) STEP * last / (last - next) else STEP
                last = next
            }
            away = kotlin.math.min(away, RING + (t.coerceAtMost(RING) - RING) * strength)
        }
        return away
    }

    /** 全部の点をちょうど満たす重みを、コレスキー分解で解く。 */
    private fun solve(): Boolean {
        val n = count
        val a = matrix
        for (i in 0 until n) {
            for (j in 0..i) a[i * n + j] = kernel(xs[i] - xs[j], ys[i] - ys[j])
            a[i * n + i] += RIDGE
        }
        for (j in 0 until n) {
            var d = a[j * n + j]
            for (m in 0 until j) d -= a[j * n + m] * a[j * n + m]
            if (d <= 1e-7f) return false
            val root = sqrt(d)
            a[j * n + j] = root
            for (i in j + 1 until n) {
                var v = a[i * n + j]
                for (m in 0 until j) v -= a[i * n + m] * a[j * n + m]
                a[i * n + j] = v / root
            }
        }
        for (v in arrayOf(vx, vy)) {
            for (i in 0 until n) {
                var sum = v[i]
                for (m in 0 until i) sum -= a[i * n + m] * v[m]
                v[i] = sum / a[i * n + i]
            }
            for (i in n - 1 downTo 0) {
                var sum = v[i]
                for (m in i + 1 until n) sum -= a[m * n + i] * v[m]
                v[i] = sum / a[i * n + i]
            }
        }
        return true
    }

    private fun kernel(dx: Float, dy: Float): Float {
        val d2 = (dx * dx + dy * dy) / (REACH * REACH)
        if (d2 >= 1f) return 0f
        val d = sqrt(d2)
        val q = (1 - d) * (1 - d)
        return q * q * (4 * d + 1)
    }

    private fun slimProfile(t: Float): Float =
        smoothStep(-1.05f, 0.70f, t)

    /** 小さいうちはそのまま、[limit] に近づくほど伸びにくくする。 */
    private fun softLimit(x: Float, limit: Float): Float = limit * tanh(x / limit)

    private fun bump(t: Float, center: Float, width: Float): Float {
        val d = ((t - center) / width).coerceIn(-1f, 1f)
        return (1 - d * d) * (1 - d * d)
    }

    companion object {
        // どれも、いちばん強くしたとき（値 1）の量。長さは顔の幅に対する割合。
        const val SLIM = 0.19f
        const val SLIM_UP = 0.080f
        const val JAW = 0.13f
        const val CHEEKBONE = 0.10f
        const val CHIN = 0.060f
        const val FOREHEAD = 0.085f
        const val EYE_WIDE = 0.22f
        const val EYE_TALL = 0.34f
        const val EYE_APART = 0.030f
        const val EYE_TILT = 0.17f
        const val NOSE_WING = 0.24f
        const val NOSE_BRIDGE = 0.16f
        const val MOUTH = 0.18f
        const val MOUTH_CORNER = 0.030f

        /** 輪郭の細さの頭打ち。ここまでなら、いくつ重ねても顔が崩れない。 */
        const val MAX_NARROW = 0.27f
        const val SLIM_INNER = 0.07f

        private const val REACH = 0.62f
        private const val RING = 0.34f

        /** となりの顔が近いときの、[RING] のいちばん短い長さと、境目からの余裕。 */
        private const val MIN_RING = 0.10f
        private const val NEAR_BORDER = 0.10f
        private const val STEP = 0.04f

        /** 動きを半分にする輪の、輪郭からの近さと割合。 */
        private const val HALF_WAY = 0.50f
        private const val HALF = 0.5f
        private const val RIDGE = 0.004f
        private const val MIN_AREA = 0.18f
        private const val EYE_CM = 2.6f
        private const val FACE_CM = 12f
        private const val MAX_CONTROLS = 176
        private val UNDER_EYES = intArrayOf(230, 232, 121, 450, 452, 350)
        private val EYES = listOf(FacePoint.RIGHT_EYE to -1f, FacePoint.LEFT_EYE to 1f)
    }

    /**
     * ずれを持つ格子。顔の中は細かく、外は粗く。どの顔でも同じ場所（顔の中の長さ）に置く。
     */
    object Grid {
        private val columns = lines(-1.2f, -0.56f, 0.56f, 1.2f, 0.036f)
        private val rows = lines(-1.25f, -0.62f, 0.92f, 1.45f, 0.038f)
        val COLUMNS = columns.size
        val ROWS = rows.size
        val POINTS = COLUMNS * ROWS
        val LEFT = columns.first()
        val RIGHT = columns.last()
        val TOP = rows.first()
        val BOTTOM = rows.last()

        fun x(i: Int) = columns[i % COLUMNS]

        fun y(i: Int) = rows[i / COLUMNS]

        /** 何列目か（間は小数）。 */
        fun columnOf(x: Float) = indexIn(columns, x)

        fun rowOf(y: Float) = indexIn(rows, y)

        private fun indexIn(lines: FloatArray, v: Float): Float {
            var i = 0
            while (i < lines.size - 2 && lines[i + 1] < v) i++
            return i + ((v - lines[i]) / (lines[i + 1] - lines[i])).coerceIn(0f, 1f)
        }

        /** 端では必ず 0。元の絵とつながる。 */
        fun fade(i: Int): Float {
            val fx = 1f - smoothStep(0.85f, 1f, max(x(i) / RIGHT, x(i) / LEFT))
            val fy = 1f - smoothStep(0.85f, 1f, max(y(i) / BOTTOM, y(i) / TOP))
            return fx * fy
        }

        fun triangles(): ShortArray {
            val out = ShortArray((COLUMNS - 1) * (ROWS - 1) * 6)
            var n = 0
            for (r in 0 until ROWS - 1) for (c in 0 until COLUMNS - 1) {
                val a = r * COLUMNS + c
                for (v in intArrayOf(a, a + COLUMNS, a + 1, a + 1, a + COLUMNS, a + COLUMNS + 1)) out[n++] = v.toShort()
            }
            return out
        }

        private fun lines(from: Float, denseFrom: Float, denseTo: Float, to: Float, step: Float): FloatArray {
            fun part(a: Float, b: Float, each: Float): List<Float> {
                val n = Math.round((b - a) / each)
                return List(n) { a + (b - a) * it / n }
            }
            return (part(from, denseFrom, 0.1f) + part(denseFrom, denseTo, step) + part(denseTo, to, 0.1f) + to).toFloatArray()
        }
    }
}

/** [from] で 0、[to] で 1。[from] が大きければ逆向き。 */
internal fun smoothStep(from: Float, to: Float, x: Float): Float {
    val t = ((x - from) / (to - from)).coerceIn(0f, 1f)
    return t * t * (3 - 2 * t)
}
