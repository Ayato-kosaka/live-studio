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
import java.util.zip.GZIPInputStream
import java.util.zip.GZIPOutputStream
import javax.imageio.ImageIO
import kotlin.math.roundToInt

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

/**
 * モデルの答えを、呼ばれた順に覚えておく・その順に返す。
 * 合成の試験が、モデルを動かす道具の無い所でも同じ顔の点で走るように使う（入れ直し方は `docs/beauty.md`）。
 */
internal class FaceTape private constructor(private val calls: MutableList<Pair<Char, FloatArray>>, private val real: FaceNets?) : FaceNets {
    private var at = 0

    /** 真のあいだは「顔が無い」と答える。 */
    var empty = false

    private fun next(kind: Char, size: Int, ask: (FloatArray) -> Unit): FloatArray {
        if (real != null) return FloatArray(size).also(ask).also { calls += kind to it }
        // 覚えたあとは落ち着いた答えだけなので、同じ種類の最後のぶんをくり返す。
        val i = (at until calls.size).firstOrNull { calls[it].first == kind }
        if (i != null) at = i + 1
        return (i?.let(calls::get) ?: calls.last { it.first == kind }).second
    }

    override fun detect(rgb: ByteBuffer, boxes: FloatArray, scores: FloatArray) {
        val all = next('d', boxes.size + scores.size) { all ->
            checkNotNull(real).detect(rgb, boxes, scores)
            boxes.copyInto(all)
            scores.copyInto(all, boxes.size)
        }
        all.copyInto(boxes, 0, 0, boxes.size)
        all.copyInto(scores, 0, boxes.size)
        if (empty) scores.fill(-100f)
    }

    override fun landmarks(rgb: ByteBuffer, points: FloatArray): Float {
        val all = next('m', points.size + 1) { all ->
            all[points.size] = checkNotNull(real).landmarks(rgb, points)
            points.copyInto(all)
        }
        all.copyInto(points, 0, 0, points.size)
        return if (empty) 0f else all[points.size]
    }

    override fun close() = Unit

    fun save(file: File) = DataOutputStream(GZIPOutputStream(file.outputStream())).use { out ->
        out.writeInt(calls.size)
        for ((kind, values) in calls) {
            out.writeChar(kind.code)
            out.writeInt(values.size)
            // 小数第2位まで。画素の 1/100 で、合成には足りる。
            values.forEach { out.writeInt((it * 100).roundToInt()) }
        }
    }

    companion object {
        fun record(real: FaceNets) = FaceTape(mutableListOf(), real)

        fun open(name: String): FaceTape {
            val stream = checkNotNull(FaceTape::class.java.getResourceAsStream("/face/$name.tape")) { name }
            return DataInputStream(GZIPInputStream(stream).buffered()).use { input ->
                val calls = MutableList(input.readInt()) {
                    val kind = input.readChar()
                    kind to FloatArray(input.readInt()) { input.readInt() / 100f }
                }
                FaceTape(calls, null)
            }
        }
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

    /** 端末の向きと、OS による左右の反転。ふだんは、はじめから立っている絵。 */
    var turned: Pair<SourceShape, Int>? = null

    fun item(texture: Int, w: Int, h: Int, frame: Frame = Frame.FULL, radius: Float = 0f, opacity: Float = 1f, face: FacePass? = null): DrawItem.Camera {
        val (source, rotation) = turned ?: (SourceShape(w, h, followsDevice = false) to 0)
        return DrawItem.Camera(texture, Geometry.FLIP_Y, source, rotation, frame, opacity, radius, face)
    }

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
