package app.livecaster.media.input

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.SurfaceTexture
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.view.Surface
import app.livecaster.core.scene.CameraFacing
import app.livecaster.media.CameraCapabilities
import app.livecaster.media.EngineCapabilities
import app.livecaster.media.EngineFailure
import app.livecaster.media.audio.AudioSpec
import app.livecaster.media.camera.MemoryPairStore
import app.livecaster.media.camera.PairProfile
import app.livecaster.media.camera.PairRate
import app.livecaster.media.camera.PairStore
import app.livecaster.media.gl.SourceShape
import java.io.IOException
import java.util.concurrent.CountDownLatch
import kotlin.math.PI
import kotlin.math.sin

/**
 * カメラとマイクの代わりに、生成した絵・録画したファイルと、一定の高さの音を流す。
 * カメラの無いエミュレーターでの E2E と、同じ映像で熱を比べる測定に使う。
 */
class SyntheticInputs(
    private val context: Context,
    /** null なら生成した絵。前後どちらのカメラにも同じファイルを流す。 */
    private val video: Uri? = null,
    /** 0 なら無音。 */
    private val toneHz: Int = 440,
    /** false なら、前後を同時に使えない端末として動く（小窓は写真になる）。 */
    frontAndBackTogether: Boolean = true,
    override val stallLimits: StallLimits = StallLimits(),
) : MediaInputs {
    override val pairs: PairStore = MemoryPairStore(
        PairProfile(frontAndBackTogether, rates = CameraFacing.entries.associateWith { PairRate(main = 30, pip = 15) }),
    )

    override val capabilities = EngineCapabilities(
        cameras = CameraFacing.entries.map {
            CameraCapabilities(
                facing = it,
                minZoom = 1f,
                maxZoom = 1f,
                minExposureEv = 0f,
                maxExposureEv = 0f,
                hasTorch = false,
                hasStabilization = false,
            )
        },
        frontAndBackTogether = frontAndBackTogether,
    )

    override val followsDeviceRotation get() = false

    override fun hasPermission() = true

    override fun createVideo(facing: CameraFacing): FrameSource =
        video?.let { VideoFileSource(context.applicationContext, it) } ?: PatternSource(facing)

    override fun createMic(): MicSource = ToneMic(toneHz)

    companion object {
        /** [PatternSource] の地の色。試験で、どのカメラの絵が出ているかを見分ける。 */
        fun patternColor(facing: CameraFacing): Int = if (facing == CameraFacing.BACK) Color.GREEN else Color.BLUE
    }
}

/** 地の色に、上の端の白い帯と、動く四角を描く。帯で上下、四角で動いていることが分かる。 */
internal class PatternSource(private val facing: CameraFacing) : FrameSource {
    private val thread = HandlerThread("pattern").apply { start() }
    private val handler = Handler(thread.looper)
    private val paint = Paint()
    private var surface: Surface? = null
    private var request: FrameRequest? = null
    private var listener: FrameSource.Listener? = null
    private var output: SurfaceTexture? = null
    private var shape = SourceShape(1, 1, followsDevice = false)
    private var frame = 0
    private var nextAtMs = 0L

    override val usesBootTime get() = false

    override fun open(output: SurfaceTexture, request: FrameRequest, listener: FrameSource.Listener) {
        handler.post {
            this.output = output
            this.listener = listener
            surface = Surface(output)
            apply(request)
            nextAtMs = SystemClock.uptimeMillis()
            tick()
        }
    }

    override fun update(request: FrameRequest) {
        handler.post { if (surface != null) apply(request) }
    }

    private fun apply(next: FrameRequest) {
        val sizeChanged = request?.shortSide != next.shortSide
        request = next
        if (!sizeChanged) return
        shape = SourceShape(next.shortSide, next.shortSide * 16 / 9, followsDevice = false)
        output?.setDefaultBufferSize(shape.width, shape.height)
        listener?.onShape(shape)
    }

    private fun tick() {
        val target = surface ?: return
        val fps = request?.fps ?: return
        val canvas = target.lockCanvas(null)
        draw(canvas)
        target.unlockCanvasAndPost(canvas)
        frame++
        nextAtMs = maxOf(nextAtMs + 1_000 / fps, SystemClock.uptimeMillis())
        handler.postAtTime(::tick, nextAtMs)
    }

    private fun draw(canvas: Canvas) {
        val w = canvas.width.toFloat()
        val h = canvas.height.toFloat()
        canvas.drawColor(SyntheticInputs.patternColor(facing))
        paint.color = Color.WHITE
        canvas.drawRect(0f, 0f, w, h * 0.1f, paint)
        paint.color = Color.RED
        val x = (frame % 60) / 60f * w * 0.8f
        canvas.drawRect(x, h * 0.45f, x + w * 0.2f, h * 0.55f, paint)
    }

    override fun close(onClosed: () -> Unit) {
        handler.post {
            handler.removeCallbacksAndMessages(null)
            surface?.release()
            surface = null
            onClosed()
            thread.quitSafely()
        }
    }
}

/** 録画したファイルを、元の速さで繰り返し流す。 */
internal class VideoFileSource(private val context: Context, private val uri: Uri) : FrameSource {
    @Volatile
    private var closed = false
    private val finished = CountDownLatch(1)

    override val usesBootTime get() = false

    override fun open(output: SurfaceTexture, request: FrameRequest, listener: FrameSource.Listener) {
        Thread({ run(output, listener) }, "video-file").start()
    }

    /** ファイルの大きさとコマ数のまま流す。合成の側で間引く。 */
    override fun update(request: FrameRequest) = Unit

    private fun run(output: SurfaceTexture, listener: FrameSource.Listener) {
        val surface = Surface(output)
        try {
            while (!closed) playOnce(output, surface, listener)
        } catch (e: IOException) {
            fail(listener, e)
        } catch (e: IllegalStateException) {
            fail(listener, e)
        } finally {
            surface.release()
            finished.countDown()
        }
    }

    private fun fail(listener: FrameSource.Listener, e: Exception) {
        Log.w("VideoFileSource", "ファイルを流せない", e)
        if (!closed) listener.onProblem(EngineFailure.CAMERA)
    }

    private fun playOnce(output: SurfaceTexture, surface: Surface, listener: FrameSource.Listener) {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(context, uri, null)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true
            } ?: throw IOException("映像が入っていない")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val width = format.getInteger(MediaFormat.KEY_WIDTH)
            val height = format.getInteger(MediaFormat.KEY_HEIGHT)
            val turned = format.getInteger(MediaFormat.KEY_ROTATION, 0) % 180 != 0
            output.setDefaultBufferSize(width, height)
            listener.onShape(
                SourceShape(if (turned) height else width, if (turned) width else height, followsDevice = false),
            )
            val decoder = MediaCodec.createDecoderByType(checkNotNull(format.getString(MediaFormat.KEY_MIME)))
            codec = decoder
            decoder.configure(format, surface, null, 0)
            decoder.start()
            pump(extractor, decoder)
        } finally {
            codec?.release()
            extractor.release()
        }
    }

    private fun pump(extractor: MediaExtractor, decoder: MediaCodec) {
        val info = MediaCodec.BufferInfo()
        val startNs = System.nanoTime()
        var inputDone = false
        while (!closed) {
            if (!inputDone) {
                val index = decoder.dequeueInputBuffer(5_000)
                if (index >= 0) {
                    val size = extractor.readSampleData(checkNotNull(decoder.getInputBuffer(index)), 0)
                    if (size < 0) {
                        decoder.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputDone = true
                    } else {
                        decoder.queueInputBuffer(index, 0, size, extractor.sampleTime, 0)
                        extractor.advance()
                    }
                }
            }
            val index = decoder.dequeueOutputBuffer(info, 5_000)
            if (index < 0) continue
            val showAtNs = startNs + info.presentationTimeUs * 1_000
            val waitMs = (showAtNs - System.nanoTime()) / 1_000_000
            if (waitMs > 0) Thread.sleep(waitMs)
            if (info.size > 0) decoder.releaseOutputBuffer(index, showAtNs) else decoder.releaseOutputBuffer(index, false)
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
        }
    }

    override fun close(onClosed: () -> Unit) {
        closed = true
        Thread({
            finished.await()
            onClosed()
        }, "video-file-close").start()
    }
}

/** 実際の速さで、一定の高さの音を返す。 */
internal class ToneMic(private val hz: Int) : MicSource {
    private var startNs = 0L
    private var frames = 0L
    private var blockStart = 0L

    override fun open() {
        startNs = SystemClock.elapsedRealtimeNanos()
        frames = 0
    }

    override fun read(buffer: ShortArray): Boolean {
        // 本物のマイクと同じく、読むのが遅れたら古い音は捨てて、いまの音に追いつく。
        val late = (SystemClock.elapsedRealtimeNanos() - startNs) * AudioSpec.SAMPLE_RATE / 1_000_000_000L - frames
        if (late > KEPT_FRAMES) frames += late
        for (i in buffer.indices) {
            val phase = 2 * PI * hz * ((frames + i) % AudioSpec.SAMPLE_RATE) / AudioSpec.SAMPLE_RATE
            buffer[i] = (sin(phase) * 8_000).toInt().toShort()
        }
        blockStart = startNs + frames * 1_000_000_000L / AudioSpec.SAMPLE_RATE
        frames += buffer.size
        val readyAt = startNs + frames * 1_000_000_000L / AudioSpec.SAMPLE_RATE
        val waitMs = (readyAt - SystemClock.elapsedRealtimeNanos()) / 1_000_000
        if (waitMs > 0) Thread.sleep(waitMs)
        return true
    }

    override fun lastBlockStartNs() = blockStart

    override fun close() = Unit

    private companion object {
        /** [AudioRecordMic] が溜めておくのと同じくらいの長さ。 */
        const val KEPT_FRAMES = AudioSpec.SAMPLE_RATE / 5
    }
}
