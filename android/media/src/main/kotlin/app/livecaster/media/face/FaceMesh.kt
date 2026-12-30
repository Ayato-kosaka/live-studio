package app.livecaster.media.face

import java.io.DataInputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.InflaterInputStream

/**
 * 顔の点の網。`tools/beauty/make_face_assets.py` が作ったファイルを読む。iPhone も同じファイルを使う。
 * 点の番号は MediaPipe の顔の点と同じ（0〜467。468〜477 は瞳で、網には入らない）。
 */
internal class FaceMesh private constructor(
    /** 標準の顔の立体の位置（cm。x は絵の右、y は上、z は手前）。 */
    val shape: FloatArray,
    /** 塗る場所の面での座標。左上が (0, 0)。ひろげた点のぶんが後ろに続く。 */
    val uv: FloatArray,
    /** 額の上へひろげた点の、もとの点と、ひろげる割合。番号は [MESH_POINTS] から。 */
    val topOf: ShortArray,
    val topReach: FloatArray,
    /** 顔の表の三角形。目と口の内側を含まない。 */
    val skin: ShortArray,
    /** 左右の目の内側。 */
    val eyes: ShortArray,
    /** 口の内側。 */
    val mouth: ShortArray,
) {
    companion object {
        const val POINTS = 478
        const val MESH_POINTS = 468
        const val REGION_SIZE = 512
        const val REGION_MAPS = 4

        val shared: FaceMesh by lazy { open("mesh.bin").use(::read) }

        private fun read(stream: InputStream): FaceMesh {
            val bytes = stream.readBytes()
            val b = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
            val points = b.int
            check(points == MESH_POINTS)
            val top = b.int
            val sizes = IntArray(3) { b.int }
            fun floats(count: Int) = FloatArray(count) { b.float }
            val shape = floats(points * 3)
            val uv = floats(points * 2)
            val topOf = ShortArray(top) { b.short }
            val reach = floats(top)
            val topUv = floats(top * 2)
            fun triangles(count: Int) = ShortArray(count * 3) { b.short }
            return FaceMesh(shape, uv + topUv, topOf, reach, triangles(sizes[0]), triangles(sizes[1]), triangles(sizes[2]))
        }

        /** 塗る場所の面（RGBA）を順に渡す。 */
        fun readRegions(use: (index: Int, rgba: ByteBuffer) -> Unit) {
            val bytes = ByteArray(REGION_SIZE * REGION_SIZE * 4)
            val direct = ByteBuffer.allocateDirect(bytes.size)
            DataInputStream(InflaterInputStream(open("region.bin"))).use { input ->
                repeat(REGION_MAPS) { index ->
                    input.readFully(bytes)
                    direct.clear()
                    direct.put(bytes).flip()
                    use(index, direct)
                }
            }
        }

        private fun open(name: String): InputStream =
            checkNotNull(FaceMesh::class.java.getResourceAsStream("/app/livecaster/media/face/$name")) { "顔の素材が無い: $name" }
    }
}

/** 顔の点の番号。「右」は写っている人の右（鏡でない絵では左側）。 */
internal object FacePoint {
    const val TOP = 10
    const val CHIN = 152
    const val RIGHT_EDGE = 234
    const val LEFT_EDGE = 454
    const val RIGHT_TEMPLE = 127
    const val LEFT_TEMPLE = 356
    const val RIGHT_EYE_OUTER = 33
    const val RIGHT_EYE_INNER = 133
    const val LEFT_EYE_OUTER = 263
    const val LEFT_EYE_INNER = 362
    const val NOSE_TIP = 4
    const val RIGHT_MOUTH = 61
    const val LEFT_MOUTH = 291

    val OVAL = intArrayOf(
        10, 338, 297, 332, 284, 251, 389, 356, 454, 323, 361, 288, 397, 365, 379, 378, 400, 377,
        152, 148, 176, 149, 150, 136, 172, 58, 132, 93, 234, 127, 162, 21, 54, 103, 67, 109,
    )
    val RIGHT_EYE = intArrayOf(33, 7, 163, 144, 145, 153, 154, 155, 133, 173, 157, 158, 159, 160, 161, 246)
    val LEFT_EYE = intArrayOf(263, 249, 390, 373, 374, 380, 381, 382, 362, 398, 384, 385, 386, 387, 388, 466)
    val RIGHT_BROW = intArrayOf(70, 105, 107, 46, 52, 55)
    val LEFT_BROW = intArrayOf(300, 334, 336, 276, 282, 285)
    val LIPS = intArrayOf(61, 40, 37, 0, 267, 270, 291, 321, 314, 17, 84, 91)
    val RIGHT_WING = intArrayOf(129, 64, 98)
    val LEFT_WING = intArrayOf(358, 294, 327)
    val RIGHT_BRIDGE = intArrayOf(193, 122, 196, 236)
    val LEFT_BRIDGE = intArrayOf(417, 351, 419, 456)
    val MID_LINE = intArrayOf(168, 6, 195, 4)

    /** 口とあごが動いても動かない点。頭の向きは、これだけで決める。 */
    val RIGID = intArrayOf(
        10, 109, 338, 67, 297, 54, 284, 127, 356, 234, 454, 151, 9, 8, 168, 6, 197, 195, 5, 4, 1,
        33, 133, 263, 362, 130, 359, 129, 358, 98, 327, 122, 351, 116, 345, 34, 264,
    )
}
