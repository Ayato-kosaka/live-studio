package app.livecaster.media.gl

import app.livecaster.core.scene.Frame

/** 画面に描くもの1つ。並びの後ろほど手前。 */
internal sealed interface DrawItem {
    val frame: Frame
    val opacity: Float

    class Camera(
        val texture: Int,
        /** SurfaceTexture が返す行列。 */
        val surfaceMatrix: FloatArray,
        val source: SourceShape,
        val deviceRotation: Int,
        override val frame: Frame,
        override val opacity: Float,
        /** 0〜1。1 で短辺の半分。 */
        val cornerRadius: Float = 0f,
        val beauty: BeautyPlan? = null,
    ) : DrawItem

    class Picture(
        val texture: Int,
        val external: Boolean,
        /** 貼り付けの中の位置（左下が原点）→ テクスチャの座標。 */
        val textureMatrix: FloatArray,
        override val frame: Frame,
        override val opacity: Float,
        val content: ContentRect = ContentRect.FULL,
        /** 出入りの動き。1 で等倍。 */
        val scale: Float = 1f,
    ) : DrawItem
}

/**
 * 1回の合成（仕様2章）。カメラ・美肌・色・貼り付けを、描き先1つに1度で描く。
 * GL のスレッドだけから使う。
 */
internal class Compositor(private val gl: GlApi) : AutoCloseable {
    private class Program(val id: Int, private val uniforms: Map<String, Int>) {
        operator fun get(name: String): Int = uniforms.getValue(name)
    }

    private val programs = HashMap<ProgramKey, Program>()
    private val vertex = Shaders.vertex()
    private var smooth: RenderTarget? = null

    /** [target] が null なら、いまの EGL の面へ。 */
    fun draw(items: List<DrawItem>, color: ColorAdjust?, target: RenderTarget?, width: Int, height: Int) {
        // 途中で描き先を行き来すると、タイル型の GPU では中身の退避が起きて熱になる。美肌の下ごしらえを先に終わらせる。
        val beautified = items.firstOrNull { it is DrawItem.Camera && it.beauty != null } as DrawItem.Camera?
        if (beautified != null) prepareSmooth(beautified, width, height) else dropSmooth()

        gl.bindTarget(target, width, height)
        gl.clear()
        for (item in items) {
            if (item.opacity <= 0f) continue
            when (item) {
                is DrawItem.Camera -> drawCamera(item, color, item === beautified, width, height)
                is DrawItem.Picture -> drawPicture(item, width, height)
            }
        }
        gl.checkError("合成")
    }

    /** 合成済みの画をそのまま写す。[target] と縦横比が違えば、全体が入るように余白を付ける。 */
    fun blit(source: RenderTarget, width: Int, height: Int) {
        gl.bindTarget(null, width, height)
        gl.clear()
        val fit = ContentRect.fitInside(source.width, source.height, Frame.FULL, width, height)
        val program = use(ProgramKey.Picture(external = false))
        gl.setBlending(false)
        gl.bindTexture(0, source.texture, external = false)
        gl.uniform(program["uSource"], 0)
        gl.uniform(program["uOpacity"], 1f)
        gl.uniformMatrix(program["uTex"], Geometry.IDENTITY)
        gl.uniformMatrix(program["uMvp"], Geometry.placement(Frame.FULL, width, height, fit))
        gl.drawQuad()
        gl.checkError("写し")
    }

    private fun prepareSmooth(item: DrawItem.Camera, width: Int, height: Int) {
        val plan = checkNotNull(item.beauty)
        val w = (item.frame.width * width / plan.downscale).toInt().coerceIn(16, width)
        val h = (item.frame.height * height / plan.downscale).toInt().coerceIn(16, height)
        val target = smooth?.takeIf { it.width == w && it.height == h } ?: run {
            dropSmooth()
            gl.createTarget(w, h).also { smooth = it }
        }
        gl.bindTarget(target, w, h)
        gl.clear()
        gl.setBlending(false)
        val program = use(ProgramKey.Beauty(gl.external, plan.taps))
        val tex = textureMatrix(item, width, height)
        gl.bindTexture(0, item.texture, gl.external)
        gl.uniform(program["uSource"], 0)
        gl.uniformMatrix(program["uTex"], tex)
        gl.uniformMatrix(program["uMvp"], Geometry.FULLSCREEN)
        // 解像度を落としても、顔に対するぼかしの広さを変えない。基準は 1080p の縮め先（短辺540）。
        val spread = minOf(w, h) / 540f
        gl.uniform(program["uStepX"], tex[0] / w * spread, tex[1] / w * spread)
        gl.uniform(program["uStepY"], tex[4] / h * spread, tex[5] / h * spread)
        gl.drawQuad()
    }

    private fun dropSmooth() {
        smooth?.let(gl::deleteTarget)
        smooth = null
    }

    private fun drawCamera(item: DrawItem.Camera, color: ColorAdjust?, beauty: Boolean, width: Int, height: Int) {
        val rounded = item.cornerRadius > 0f
        val program = use(ProgramKey.Camera(gl.external, beauty, color != null, rounded))
        gl.setBlending(rounded || item.opacity < 1f)
        gl.bindTexture(0, item.texture, gl.external)
        gl.uniform(program["uSource"], 0)
        gl.uniform(program["uOpacity"], item.opacity)
        gl.uniformMatrix(program["uTex"], textureMatrix(item, width, height))
        gl.uniformMatrix(program["uMvp"], Geometry.placement(item.frame, width, height))
        if (beauty) {
            gl.bindTexture(1, checkNotNull(smooth).texture, external = false)
            gl.uniform(program["uSmooth"], 1)
            gl.uniform(program["uStrength"], checkNotNull(item.beauty).strength)
        }
        if (color != null) {
            gl.uniformMatrix(program["uColor"], color.matrix)
            gl.uniform(program["uLift"], color.lift)
        }
        if (rounded) {
            val w = item.frame.width * width
            val h = item.frame.height * height
            gl.uniform(program["uSize"], w, h)
            gl.uniform(program["uRadius"], minOf(w, h) / 2 * item.cornerRadius)
        }
        gl.drawQuad()
    }

    private fun drawPicture(item: DrawItem.Picture, width: Int, height: Int) {
        val program = use(ProgramKey.Picture(item.external))
        gl.setBlending(true)
        gl.bindTexture(0, item.texture, item.external)
        gl.uniform(program["uSource"], 0)
        gl.uniform(program["uOpacity"], item.opacity)
        gl.uniformMatrix(program["uTex"], item.textureMatrix)
        gl.uniformMatrix(program["uMvp"], Geometry.placement(item.frame, width, height, item.content, item.scale))
        gl.drawQuad()
    }

    private fun textureMatrix(item: DrawItem.Camera, width: Int, height: Int): FloatArray {
        val crop = Geometry.cameraCrop(
            item.source,
            item.deviceRotation,
            item.frame.width * width,
            item.frame.height * height,
        )
        return Geometry.multiply(item.surfaceMatrix, crop)
    }

    private fun use(key: ProgramKey): Program {
        val program = programs.getOrPut(key) {
            val id = gl.createProgram(vertex, Shaders.fragment(key))
            // 無い名前の場所は -1 で、値を入れても無視される。
            Program(id, UNIFORMS.associateWith { gl.uniformLocation(id, it) })
        }
        gl.useProgram(program.id)
        return program
    }

    override fun close() {
        dropSmooth()
        programs.values.forEach { gl.deleteProgram(it.id) }
        programs.clear()
    }

    private companion object {
        val UNIFORMS = listOf(
            "uMvp", "uTex", "uSource", "uStepX", "uStepY", "uOpacity", "uSmooth", "uStrength", "uColor", "uLift",
            "uSize", "uRadius",
        )
    }
}
