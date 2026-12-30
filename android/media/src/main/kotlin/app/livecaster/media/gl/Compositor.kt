package app.livecaster.media.gl

import app.livecaster.core.scene.Frame
import app.livecaster.media.face.FaceLook
import app.livecaster.media.face.FaceView

/** カメラの絵に掛ける顔の補正。 */
internal class FacePass(val look: FaceLook, val faces: List<FaceView>)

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
        val face: FacePass? = null,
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
 * 1回の合成（仕様2章）。カメラ・顔の補正・色・貼り付けを、描き先1つに1度で描く。
 * GL のスレッドだけから使う。
 */
internal class Compositor(private val gl: GlApi) : AutoCloseable {
    private val programs = Programs(gl)
    private val colors = ColorPass(gl)
    private var facePainter: FacePainter? = null

    /** 小窓など、枠からはみ出させられない所の顔を先に描いておく場所。 */
    private var window: RenderTarget? = null

    /** [target] が null なら、いまの EGL の面へ。 */
    fun draw(items: List<DrawItem>, color: ColorStage?, target: RenderTarget?, width: Int, height: Int) {
        // 途中で描き先を行き来すると、タイル型の GPU では中身の退避が起きて熱になる。顔の下ごしらえを先に終わらせる。
        val faced = items.firstOrNull { it is DrawItem.Camera && it.opacity > 0f && !it.face?.faces.isNullOrEmpty() } as DrawItem.Camera?
        var drawnAhead: RenderTarget? = null
        if (faced != null) {
            val painter = facePainter()
            painter.prepare(faced, checkNotNull(faced.face))
            if (!faced.fillsCanvas()) drawnAhead = drawAhead(faced, color, painter, width, height)
        }
        if (drawnAhead == null) dropWindow()

        gl.bindTarget(target, width, height)
        gl.clear()
        for (item in items) {
            if (item.opacity <= 0f) continue
            when (item) {
                is DrawItem.Camera -> {
                    val ahead = drawnAhead.takeIf { item === faced }
                    if (ahead != null) {
                        drawCamera(ahead.texture, false, Geometry.IDENTITY, item, null, width, height)
                    } else {
                        drawCamera(item.texture, gl.external, textureMatrix(item, width, height), item, color, width, height)
                        if (item === faced) facePainter().draw(item, checkNotNull(item.face), color, width, height)
                    }
                }
                is DrawItem.Picture -> drawPicture(item, width, height)
            }
        }
        gl.checkError("合成")
    }

    fun facePainter(): FacePainter = facePainter ?: FacePainter(gl, programs, colors).also { facePainter = it }

    /** 顔の補正を使わなくなったら、下ごしらえの置き場を返す。 */
    fun releaseFaces() {
        facePainter?.close()
        facePainter = null
    }

    /** 合成済みの画をそのまま写す。[target] と縦横比が違えば、全体が入るように余白を付ける。 */
    fun blit(source: RenderTarget, width: Int, height: Int) {
        gl.bindTarget(null, width, height)
        gl.clear()
        val fit = ContentRect.fitInside(source.width, source.height, Frame.FULL, width, height)
        val program = programs.use(ProgramKey.Picture(external = false))
        gl.setBlending(false)
        gl.bindTexture(0, source.texture, external = false)
        gl.uniform(program["uSource"], 0)
        gl.uniform(program["uOpacity"], 1f)
        gl.uniformMatrix(program["uTex"], Geometry.IDENTITY)
        gl.uniformMatrix(program["uMvp"], Geometry.placement(Frame.FULL, width, height, fit))
        gl.drawQuad()
        gl.checkError("写し")
    }

    private fun DrawItem.Camera.fillsCanvas() = frame == Frame.FULL && opacity >= 1f && cornerRadius <= 0f

    /** 角の丸み・透け・傾きは、顔まで描き終えた1枚に掛ける。顔だけ枠の外へ出たり、二重に透けたりしないように。 */
    private fun drawAhead(item: DrawItem.Camera, color: ColorStage?, painter: FacePainter, width: Int, height: Int): RenderTarget {
        val w = (item.frame.width * width).toInt().coerceIn(16, width)
        val h = (item.frame.height * height).toInt().coerceIn(16, height)
        val target = window?.takeIf { it.width == w && it.height == h } ?: run {
            dropWindow()
            gl.createTarget(w, h).also { window = it }
        }
        gl.bindTarget(target, w, h)
        gl.clear()
        val whole = DrawItem.Camera(
            item.texture, item.surfaceMatrix, item.source, item.deviceRotation, Frame.FULL, 1f, face = item.face,
        )
        drawCamera(item.texture, gl.external, textureMatrix(whole, w, h), whole, color, w, h)
        painter.draw(whole, checkNotNull(item.face), color, w, h)
        return target
    }

    private fun dropWindow() {
        window?.let(gl::deleteTarget)
        window = null
    }

    private fun drawCamera(
        texture: Int,
        external: Boolean,
        textureMatrix: FloatArray,
        item: DrawItem.Camera,
        color: ColorStage?,
        width: Int,
        height: Int,
    ) {
        val rounded = item.cornerRadius > 0f
        val program = programs.use(ProgramKey.Camera(external, color?.adjust != null, colors.usable(color) != null, rounded))
        gl.setBlending(rounded || item.opacity < 1f)
        gl.bindTexture(0, texture, external)
        gl.uniform(program["uSource"], 0)
        gl.uniform(program["uOpacity"], item.opacity)
        gl.uniformMatrix(program["uTex"], textureMatrix)
        gl.uniformMatrix(program["uMvp"], Geometry.placement(item.frame, width, height))
        colors.bind(program, color)
        if (rounded) {
            val w = item.frame.width * width
            val h = item.frame.height * height
            gl.uniform(program["uSize"], w, h)
            gl.uniform(program["uRadius"], minOf(w, h) / 2 * item.cornerRadius)
        }
        gl.drawQuad()
    }

    private fun drawPicture(item: DrawItem.Picture, width: Int, height: Int) {
        val program = programs.use(ProgramKey.Picture(item.external))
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

    override fun close() {
        dropWindow()
        releaseFaces()
        colors.close()
        programs.close()
    }
}
