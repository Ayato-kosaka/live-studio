package app.livecaster.media.face

import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * 絵のうち、モデルに渡す正方形。座標は「立てた元の絵」の画素（左上が原点、y は下向き）。
 * [angle] は時計回りのラジアン。
 */
internal data class Roi(val cx: Float, val cy: Float, val size: Float, val angle: Float) {
    fun x(u: Float, v: Float): Float = cx + ((u - 0.5f) * cos(angle) - (v - 0.5f) * sin(angle)) * size

    fun y(u: Float, v: Float): Float = cy + ((u - 0.5f) * sin(angle) + (v - 0.5f) * cos(angle)) * size

    companion object {
        /** 絵の全体が入る正方形。余った所は端の色が延びる。 */
        fun whole(width: Int, height: Int) = Roi(width / 2f, height / 2f, max(width, height).toFloat(), 0f)

        /**
         * 顔を探す場所。1回に1か所ずつ、順に見る。
         *
         * 絵の全体を 128 画素に縮めると、短い辺の 16% より小さい顔（自撮り棒や、離れて置いた端末）は潰れて見つからない。
         * 全体のあとに、短い辺を1辺とする正方形を長い辺に沿って重ねながら見て、その約半分の大きさまで拾う。
         */
        fun sections(width: Int, height: Int): List<Roi> {
            val short = min(width, height).toFloat()
            val spare = max(width, height) - short
            // 正方形に近い絵では、全体と変わらない。
            if (spare < 0.2f * short) return listOf(whole(width, height))
            return listOf(whole(width, height)) + listOf(0.5f, 0f, 1f).map { along ->
                val at = short / 2 + spare * along
                if (width > height) Roi(at, short / 2, short, 0f) else Roi(short / 2, at, short, 0f)
            }
        }

        /** 目を結ぶ線が水平になるように回し、少し広く取る（モデルが覚えた切り方と同じ）。 */
        fun around(points: FloatArray, stride: Int = 3): Roi {
            val a = FacePoint.RIGHT_EYE_OUTER * stride
            val b = FacePoint.LEFT_EYE_OUTER * stride
            val angle = atan2(points[b + 1] - points[a + 1], points[b] - points[a])
            val c = cos(angle)
            val s = sin(angle)
            var minX = Float.MAX_VALUE
            var maxX = -Float.MAX_VALUE
            var minY = Float.MAX_VALUE
            var maxY = -Float.MAX_VALUE
            for (i in 0 until FaceMesh.MESH_POINTS) {
                val x = points[i * stride] * c + points[i * stride + 1] * s
                val y = -points[i * stride] * s + points[i * stride + 1] * c
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
            val mx = (minX + maxX) / 2
            val my = (minY + maxY) / 2
            return Roi(mx * c - my * s, mx * s + my * c, max(maxX - minX, maxY - minY) * MARGIN, angle)
        }

        const val MARGIN = 1.5f
    }
}

/** 見つけた顔1つ。 */
internal data class FaceBox(val roi: Roi, val score: Float)

/** 顔を探すモデルの生の出力を、顔の枠に直す。モデルの決まった並び（16x16 の2組と 8x8 の6組）に合わせる。 */
internal object FaceBoxes {
    private const val MIN_SCORE = 0.5f
    private const val MIN_OVERLAP = 0.3f
    private const val RIGHT_EYE = 4
    private const val LEFT_EYE = 6

    private val anchors = FloatArray(FaceNets.BOXES * 2).also { out ->
        var i = 0
        for ((cells, each) in listOf(16 to 2, 8 to 6)) {
            for (y in 0 until cells) for (x in 0 until cells) repeat(each) {
                out[i++] = (x + 0.5f) / cells
                out[i++] = (y + 0.5f) / cells
            }
        }
    }

    /** [from] は、モデルに渡した切り抜き。強いものから順に返す。 */
    fun decode(boxes: FloatArray, scores: FloatArray, from: Roi, limit: Int): List<FaceBox> {
        class Candidate(val x: Float, val y: Float, val w: Float, val h: Float, val angle: Float, val score: Float)

        val size = FaceNets.DETECT_SIZE.toFloat()
        val found = ArrayList<Candidate>()
        for (i in 0 until FaceNets.BOXES) {
            val score = 1f / (1f + exp(-scores[i].coerceIn(-100f, 100f)))
            if (score < MIN_SCORE) continue
            val at = i * FaceNets.BOX_VALUES
            val ax = anchors[i * 2]
            val ay = anchors[i * 2 + 1]
            fun x(k: Int) = boxes[at + k] / size + ax
            fun y(k: Int) = boxes[at + k + 1] / size + ay
            val angle = atan2(y(LEFT_EYE) - y(RIGHT_EYE), x(LEFT_EYE) - x(RIGHT_EYE))
            found += Candidate(x(0), y(0), boxes[at + 2] / size, boxes[at + 3] / size, angle, score)
        }
        found.sortByDescending { it.score }
        val kept = ArrayList<Candidate>()
        for (c in found) {
            if (kept.size == limit) break
            val overlaps = kept.any { k ->
                val w = min(c.x + c.w / 2, k.x + k.w / 2) - max(c.x - c.w / 2, k.x - k.w / 2)
                val h = min(c.y + c.h / 2, k.y + k.h / 2) - max(c.y - c.h / 2, k.y - k.h / 2)
                val shared = max(0f, w) * max(0f, h)
                shared / (c.w * c.h + k.w * k.h - shared) > MIN_OVERLAP
            }
            if (!overlaps) kept += c
        }
        return kept.map {
            FaceBox(Roi(from.x(it.x, it.y), from.y(it.x, it.y), max(it.w, it.h) * from.size * Roi.MARGIN, it.angle + from.angle), it.score)
        }
    }

    /** 同じ顔を指しているか。 */
    fun sameFace(a: Roi, b: Roi): Boolean = hypot(a.cx - b.cx, a.cy - b.cy) < 0.3f * min(a.size, b.size)
}
