package app.livecaster.media.face

import java.nio.ByteBuffer

/**
 * 顔を探すモデルと、点を取るモデル。どちらも MediaPipe が公開しているもの（Apache-2.0）で、端末の中だけで動く。
 * 配信に使う版は LiteRT、試験では PC の同じモデルにつなぐ。1本のスレッドから使う。
 */
internal interface FaceNets : AutoCloseable {
    /** [rgb] は 128x128、上の行から、-1〜1 の float。[boxes] は 896x16、[scores] は 896。 */
    fun detect(rgb: ByteBuffer, boxes: FloatArray, scores: FloatArray)

    /** [rgb] は 256x256、0〜1 の float。[points] は 478x3（切り抜きの画素）。@return 顔が写っている確かさ。 */
    fun landmarks(rgb: ByteBuffer, points: FloatArray): Float

    companion object {
        const val DETECT_SIZE = 128
        const val MESH_SIZE = 256
        const val BOXES = 896
        const val BOX_VALUES = 16
    }
}
