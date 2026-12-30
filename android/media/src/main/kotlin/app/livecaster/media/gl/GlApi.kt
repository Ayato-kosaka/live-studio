package app.livecaster.media.gl

import java.nio.ByteBuffer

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

    fun uniform(location: Int, x: Float, y: Float, z: Float, w: Float)

    fun uniformMatrix(location: Int, columnMajor: FloatArray)

    /** 端の色を延ばし、線形に補間するテクスチャ。 */
    fun createTexture(external: Boolean): Int

    fun deleteTexture(id: Int)

    fun bindTexture(unit: Int, id: Int, external: Boolean)

    /** RGBA を上の行から送る。[mipmap] なら縮小版も作る。 */
    fun upload(texture: Int, width: Int, height: Int, rgba: ByteBuffer, mipmap: Boolean)

    /** 色から色を引く立体の表（RGBA、[size] の3乗）。赤がいちばん速く変わる並び。 */
    fun createCube(size: Int, rgba: ByteBuffer): Int

    fun bindCube(unit: Int, id: Int)

    /** 描き先のテクスチャ（RGBA8）を持つ枠を作る。[colors] 枚へ1度に描ける。 */
    fun createTarget(width: Int, height: Int, colors: Int = 1): RenderTarget

    fun deleteTarget(target: RenderTarget)

    /** null なら、いまの EGL の面。 */
    fun bindTarget(target: RenderTarget?, width: Int, height: Int)

    /** いまの描き先を不透明の黒で塗る。タイル型の GPU では、前の中身を読み込まずに済むので描く前に必ず呼ぶ。 */
    fun clear()

    /** 透明度を掛け終えた色どうしの重ね。 */
    fun setBlending(enabled: Boolean)

    fun drawQuad()

    /** 三角形の集まり。頂点は、毎回変わる値（属性 0）と変わらない値（属性 1）を持つ。 */
    fun createMesh(movingSize: Int, fixedSize: Int, fixed: FloatArray, indices: ShortArray): Mesh

    fun deleteMesh(mesh: Mesh)

    /** 毎回変わる値を入れ替える。 */
    fun updateMesh(mesh: Mesh, moving: FloatArray)

    fun drawMesh(mesh: Mesh, first: Int = 0, count: Int = mesh.indices)

    /** 透明の黒で塗る。 */
    fun clearTransparent()

    /** [target] の下 [height] 行を、描画を止めずに読み始める。結果は [finishRead] で受け取る。 */
    fun startRead(target: RenderTarget, height: Int): PendingRead

    /** 読み終わっていれば [into] に写して true。false なら、次のコマでもう一度呼ぶ。 */
    fun finishRead(read: PendingRead, into: ByteBuffer): Boolean

    fun cancelRead(read: PendingRead)

    /** 溜まった失敗があれば [GlException]。 */
    fun checkError(where: String)
}

internal class RenderTarget(val framebuffer: Int, val textures: IntArray, val width: Int, val height: Int) {
    val texture: Int get() = textures[0]
}

internal class Mesh(
    val array: Int,
    val movingBuffer: Int,
    val fixedBuffer: Int,
    val indexBuffer: Int,
    val vertices: Int,
    val movingSize: Int,
    val indices: Int,
)

internal class PendingRead(val buffer: Int, val fence: Long, val bytes: Int)
