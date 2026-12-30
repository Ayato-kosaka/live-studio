package app.livecaster.media.face

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max
import kotlin.math.min

/** 1つのコマから切り抜いた小さい絵。1辺 256 の枠を縦に並べ、最後に顔を探す用の 128 の枠が付く。 */
internal class FaceSheet(
    val atNs: Long,
    /** 番号（負は新しい顔）と切り抜いた場所。 */
    val faces: List<Pair<Int, Roi>>,
    /** 顔を探す用の切り抜き。このコマで探さないなら null。 */
    val searched: Roi?,
    /** どのカメラの絵か。 */
    val source: Any,
) {
    val rows: Int get() = faces.size * FaceNets.MESH_SIZE + if (searched != null) FaceNets.DETECT_SIZE else 0
}

/** 小さい絵をモデルにかけ、元の絵の座標に直す。映像を扱わないスレッドで動く。状態を持つのは入れ物だけ。 */
internal class FaceReader(private val nets: FaceNets) {
    private val meshInput = floats(FaceNets.MESH_SIZE)
    private val detectInput = floats(FaceNets.DETECT_SIZE)
    private val points = FloatArray(FaceMesh.POINTS * 3)
    private val boxes = FloatArray(FaceNets.BOXES * FaceNets.BOX_VALUES)
    private val scores = FloatArray(FaceNets.BOXES)

    /** [pixels] は RGBA、上の行から、1行 [FaceNets.MESH_SIZE] 画素。 */
    fun read(sheet: FaceSheet, pixels: ByteBuffer): FaceReport {
        val samples = sheet.faces.mapIndexed { index, (id, roi) ->
            val at = index * FaceNets.MESH_SIZE
            fill(meshInput, pixels, at, FaceNets.MESH_SIZE, 1f / 255, 0f)
            val presence = nets.landmarks(meshInput, points)
            val colors = measure(pixels, at)
            FaceSample(id, toView(roi), presence, colors)
        }
        val found = sheet.searched?.let { from ->
            fill(detectInput, pixels, sheet.faces.size * FaceNets.MESH_SIZE, FaceNets.DETECT_SIZE, 2f / 255, -1f)
            nets.detect(detectInput, boxes, scores)
            FaceBoxes.decode(boxes, scores, from, MAX_FACES)
        }
        return FaceReport(sheet.atNs, samples, found, sheet.source)
    }

    private fun toView(roi: Roi): FloatArray {
        val out = FloatArray(points.size)
        for (i in 0 until FaceMesh.POINTS) {
            val u = points[i * 3] / FaceNets.MESH_SIZE
            val v = points[i * 3 + 1] / FaceNets.MESH_SIZE
            out[i * 3] = roi.x(u, v)
            out[i * 3 + 1] = roi.y(u, v)
            out[i * 3 + 2] = points[i * 3 + 2] / FaceNets.MESH_SIZE * roi.size
        }
        return out
    }

    private fun fill(into: ByteBuffer, pixels: ByteBuffer, row: Int, size: Int, scale: Float, offset: Float) {
        into.clear()
        for (y in 0 until size) {
            var at = (row + y) * FaceNets.MESH_SIZE * 4
            repeat(size) {
                into.putFloat((pixels.get(at).toInt() and 0xff) * scale + offset)
                into.putFloat((pixels.get(at + 1).toInt() and 0xff) * scale + offset)
                into.putFloat((pixels.get(at + 2).toInt() and 0xff) * scale + offset)
                at += 4
            }
        }
        into.flip()
    }

    /** 色を、点のまわりの明るさの順位で、真ん中より少し上だけを平均して決める。てかり・ほくろ・前髪に引っぱられない。 */
    private fun measure(pixels: ByteBuffer, row: Int): FaceColors {
        val skin = middle(pixels, row, SKIN.map { points[it * 3] to points[it * 3 + 1] })
        return FaceColors(
            skin, measureLip(pixels, row), mouthLine(pixels, row),
            seen(pixels, row, RIGHT_EYE, skin), seen(pixels, row, LEFT_EYE, skin),
        )
    }

    /** 目のまわりが肌の色をしている割合。前髪がかかっていれば小さい。 */
    private fun seen(pixels: ByteBuffer, row: Int, around: IntArray, skin: FloatArray): Float {
        var good = 0
        for (i in around) {
            val c = middle(pixels, row, listOf(points[i * 3] to points[i * 3 + 1]))
            val ratio = luma(c) / luma(skin).coerceAtLeast(0.03f)
            val sum = (c[0] + c[1] + c[2]).coerceAtLeast(0.05f)
            val base = (skin[0] + skin[1] + skin[2]).coerceAtLeast(0.05f)
            val shift = kotlin.math.abs(c[0] / sum - skin[0] / base) + kotlin.math.abs(c[2] / sum - skin[2] / base)
            if (ratio in 0.42f..1.7f && shift < 0.11f) good++
        }
        return good.toFloat() / around.size
    }

    /** 上下の唇の間の暗い線の濃さ。手やマイクの上に点が乗っているときは、線が無い。 */
    private fun mouthLine(pixels: ByteBuffer, row: Int): Float {
        var sum = 0f
        for ((a, b) in MOUTH) {
            val x = (points[a * 3] + points[b * 3]) / 2
            val y = (points[a * 3 + 1] + points[b * 3 + 1]) / 2
            val rows = (-7..7).map { luma(at(pixels, row, x.toInt(), y.toInt() + it)) }
            // 唇の膨らみやゆるい陰では反応しないよう、両わきとの差で見る。
            val dark = (4..10).minOf { i -> rows[i] - min(rows[i - 4], rows[i + 4]) }
            sum += -dark / max(0.05f, rows.average().toFloat())
        }
        return sum / MOUTH.size
    }

    private fun at(pixels: ByteBuffer, row: Int, x: Int, y: Int): FloatArray {
        val i = ((row + y.coerceIn(0, FaceNets.MESH_SIZE - 1)) * FaceNets.MESH_SIZE + x.coerceIn(0, FaceNets.MESH_SIZE - 1)) * 4
        return FloatArray(3) { (pixels.get(i + it).toInt() and 0xff) / 255f }
    }

    private fun luma(c: FloatArray) = 0.2126f * c[0] + 0.7152f * c[1] + 0.0722f * c[2]

    private fun measureLip(pixels: ByteBuffer, row: Int): FloatArray =
        middle(pixels, row, LIP.map { (a, b) ->
            (points[a * 3] + points[b * 3]) / 2 to (points[a * 3 + 1] + points[b * 3 + 1]) / 2
        })

    private fun middle(pixels: ByteBuffer, row: Int, at: List<Pair<Float, Float>>): FloatArray {
        val found = ArrayList<FloatArray>()
        for ((px, py) in at) for (dy in -2..2 step 2) for (dx in -2..2 step 2) {
            val x = px.toInt() + dx
            val y = py.toInt() + dy
            if (x !in 0 until FaceNets.MESH_SIZE || y !in 0 until FaceNets.MESH_SIZE) continue
            val i = ((row + y) * FaceNets.MESH_SIZE + x) * 4
            found += FloatArray(3) { (pixels.get(i + it).toInt() and 0xff) / 255f }
        }
        if (found.isEmpty()) return floatArrayOf(0.5f, 0.4f, 0.35f)
        found.sortBy { 0.2126f * it[0] + 0.7152f * it[1] + 0.0722f * it[2] }
        val core = found.subList(found.size / 2, (found.size * 17 / 20).coerceAtLeast(found.size / 2 + 1))
        return FloatArray(3) { k -> core.sumOf { it[k].toDouble() }.toFloat() / core.size }
    }

    companion object {
        const val MAX_FACES = 3
        private val SKIN = intArrayOf(50, 280, 205, 425, 117, 346, 151, 108, 337, 199, 187, 411)
        private val RIGHT_EYE = intArrayOf(27, 28, 56, 230, 229, 119, 118, 65, 52)
        private val LEFT_EYE = intArrayOf(257, 258, 286, 450, 449, 348, 347, 295, 282)
        private val MOUTH = listOf(13 to 14, 82 to 87, 312 to 317, 81 to 178, 311 to 402)
        private val LIP = listOf(0 to 13, 37 to 82, 267 to 312, 17 to 14, 84 to 87, 314 to 317, 40 to 80, 270 to 310, 91 to 88, 321 to 318)

        private fun floats(size: Int): ByteBuffer =
            ByteBuffer.allocateDirect(size * size * 3 * 4).order(ByteOrder.nativeOrder())
    }
}
