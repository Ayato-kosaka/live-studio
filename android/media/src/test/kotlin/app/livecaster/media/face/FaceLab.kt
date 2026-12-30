package app.livecaster.media.face

import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.Frame
import app.livecaster.media.engine.FaceScout
import app.livecaster.media.gl.ColorAdjust
import app.livecaster.media.gl.ColorStage
import app.livecaster.media.gl.Compositor
import app.livecaster.media.gl.DrawItem
import app.livecaster.media.gl.FacePass
import app.livecaster.media.gl.Geometry
import app.livecaster.media.gl.JvmGl
import app.livecaster.media.gl.Picture
import app.livecaster.media.gl.RenderTarget
import app.livecaster.media.gl.SourceShape
import java.awt.image.BufferedImage
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import javax.imageio.ImageIO

/** アプリと同じモデルを、PC の LiteRT（`tools/beauty/net_server.py`）で動かす。 */
internal class PythonNets(python: String, script: String, models: String) : FaceNets {
    private val process = ProcessBuilder(python, "-I", script, "$models/face_detector.tflite", "$models/face_landmarks_detector.tflite")
        .redirectError(ProcessBuilder.Redirect.to(File("/dev/null"))).start()
    private val out = DataOutputStream(process.outputStream.buffered(1 shl 20))
    private val input = DataInputStream(process.inputStream.buffered(1 shl 16))

    private fun call(kind: Char, rgb: ByteBuffer, vararg into: FloatArray) {
        out.write(kind.code)
        val bytes = ByteArray(rgb.remaining()).also { rgb.duplicate().get(it) }
        out.write(bytes)
        out.flush()
        for (values in into) {
            val raw = ByteArray(values.size * 4)
            input.readFully(raw)
            ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer().get(values)
        }
    }

    override fun detect(rgb: ByteBuffer, boxes: FloatArray, scores: FloatArray) = call('d', rgb, boxes, scores)

    override fun landmarks(rgb: ByteBuffer, points: FloatArray): Float = FloatArray(1).also { call('m', rgb, points, it) }[0]

    override fun close() {
        out.close()
        process.waitFor()
    }
}

/** 絵1枚か連続の絵に、アプリと同じ道すじ（検出 → 追跡 → 合成）で補正をかける。 */
internal class FaceLab(private val gl: JvmGl, private val nets: FaceNets) : AutoCloseable {
    private object Now : FaceScout.Work {
        override fun run(block: () -> Unit) = block()

        override fun close() = Unit
    }

    val compositor = Compositor(gl)
    private val budget = FaceBudget()

    /** モデルは使い回すので、探す側が閉じても閉じない。 */
    private val lent = object : FaceNets by nets {
        override fun close() = Unit
    }

    fun newScout() = FaceScout(gl, { lent }, Now)

    var scout = newScout()

    fun item(texture: Int, w: Int, h: Int, frame: Frame = Frame.FULL, radius: Float = 0f, opacity: Float = 1f, face: FacePass? = null) =
        DrawItem.Camera(texture, Geometry.FLIP_Y, SourceShape(w, h, followsDevice = false), 0, frame, opacity, radius, face)

    /** 止まった絵を、追跡が落ち着くまで見せる。 */
    fun settle(texture: Int, w: Int, h: Int, frames: Int = 24): List<FaceView> {
        scout.close()
        scout = newScout()
        var faces = emptyList<FaceView>()
        for (i in 0 until frames) faces = scout.look(item(texture, w, h), compositor.facePainter(), i * 33_333_333L + 1, 15)
        return faces
    }

    fun draw(texture: Int, w: Int, h: Int, faces: List<FaceView>, settings: EffectSettings, target: RenderTarget) {
        val look = budget.next(settings, COOL, 0)
        val pass = look?.takeIf { faces.isNotEmpty() }?.let { FacePass(it, faces) }
        compositor.draw(listOf(item(texture, w, h, face = pass)), stage(settings), target, target.width, target.height)
    }

    fun render(texture: Int, w: Int, h: Int, faces: List<FaceView>, settings: EffectSettings): Picture {
        val target = gl.createTarget(w, h)
        draw(texture, w, h, faces, settings, target)
        return gl.read(target).also { gl.deleteTarget(target) }
    }

    override fun close() {
        scout.close()
        compositor.close()
    }

    companion object {
        val COOL = quality(ThermalLevel.NORMAL, BeautyCap.FULL)

        fun quality(level: ThermalLevel, beauty: BeautyCap) =
            QualityState(level, Resolution.P1080, 30, 6_000, 15, beauty, PreviewMode.FULL)

        fun stage(settings: EffectSettings) = ColorStage(ColorAdjust.of(settings), settings.filter)

        fun load(gl: JvmGl, image: BufferedImage): Int =
            gl.textureOf(image.width, image.height) { x, y -> image.getRGB(x, y).toLong() or 0xff000000L }

        fun read(file: File): BufferedImage = ImageIO.read(file)
    }
}
