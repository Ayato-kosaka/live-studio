package app.livecaster.media.gl

/** GPU の失敗。文に利用者の情報を入れない。 */
internal class GlException(message: String, cause: Throwable? = null) : RuntimeException(message, cause)

/**
 * 合成に使う OpenGL ES 3.0 の口。端末では [AndroidGl]、試験では PC のソフトウェア描画につなぐ。
 * こうしておくと、端末の無い場所でも本物のシェーダーと行列で描いた結果を確かめられる。
 *
 * どれも GL のスレッドから、コンテキストを持った状態で呼ぶ。
 */
internal interface GlApi {
    /** カメラの絵（SurfaceTexture）が外部テクスチャか。試験では false。 */
    val external: Boolean

    /** 半端な状態で残さないよう、失敗したら [GlException]。 */
    fun createProgram(vertex: String, fragment: String): Int

    fun deleteProgram(id: Int)

    fun useProgram(id: Int)

    fun uniformLocation(program: Int, name: String): Int

    fun uniform(location: Int, value: Int)

    fun uniform(location: Int, x: Float)

    fun uniform(location: Int, x: Float, y: Float)

    fun uniformMatrix(location: Int, columnMajor: FloatArray)

    /** 端の色を延ばし、線形に補間するテクスチャ。 */
    fun createTexture(external: Boolean): Int

    fun deleteTexture(id: Int)

    fun bindTexture(unit: Int, id: Int, external: Boolean)

    /** 描き先のテクスチャ（RGBA8）を持つ枠を作る。 */
    fun createTarget(width: Int, height: Int): RenderTarget

    fun deleteTarget(target: RenderTarget)

    /** null なら、いまの EGL の面。 */
    fun bindTarget(target: RenderTarget?, width: Int, height: Int)

    /** いまの描き先を不透明の黒で塗る。タイル型の GPU では、前の中身を読み込まずに済むので描く前に必ず呼ぶ。 */
    fun clear()

    /** 透明度を掛け終えた色どうしの重ね。 */
    fun setBlending(enabled: Boolean)

    fun drawQuad()

    /** 溜まった失敗があれば [GlException]。 */
    fun checkError(where: String)
}

internal class RenderTarget(val framebuffer: Int, val texture: Int, val width: Int, val height: Int)
