package app.livecaster.media.input.feed

import android.graphics.SurfaceTexture
import android.media.AudioFormat as PcmFormat
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.view.Surface
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.media.EngineFailure
import app.livecaster.media.audio.AudioSpec
import app.livecaster.media.audio.Resampler
import app.livecaster.media.gl.SourceShape
import app.livecaster.media.input.FeedAudio
import app.livecaster.media.input.FeedInput
import app.livecaster.media.input.FrameRequest
import app.livecaster.media.input.FrameSource
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * 符号化されたまま届く映像と音（F-17 の外部カメラ）を、復号して場面に映す。
 *
 * 届くものは [EncodedFrameSink] で受ける。映像は場面に出ているあいだだけ、音は混ぜられているあいだだけ復号する。
 * つながっていないあいだ・場面に出していないあいだの計算は無い。
 */
class EncodedFeed : FeedInput, EncodedFrameSink, AutoCloseable {
    private val clock = PlayoutClock(DELAY_MS * 1_000)
    private val sound = FeedSound()

    @Volatile
    private var video: DecodedVideo? = null

    @Volatile
    private var videoFormat: VideoFormat? = null

    override fun createVideo(): FrameSource = DecodedVideo(clock).also { created ->
        videoFormat?.let(created::onFormat)
        video = created
    }

    override val audio: FeedAudio get() = sound

    override fun onVideoFormat(format: VideoFormat) {
        videoFormat = format
        video?.onFormat(format)
    }

    override fun onAudioFormat(format: AudioFormat) = sound.onFormat(format)

    override fun onFrame(frame: EncodedFrame) {
        clock.onArrival(frame.dtsUs, SystemClock.elapsedRealtimeNanos() / 1_000)
        when (frame.kind) {
            EncodedFrame.Kind.VIDEO -> video?.onFrame(frame)
            EncodedFrame.Kind.AUDIO -> sound.onFrame(frame)
        }
    }

    /** 送り手が切れた。止まった絵を残さない。 */
    fun onEnded() {
        videoFormat = null
        clock.reset()
        video?.onEnded()
        sound.onEnded()
    }

    override fun close() = sound.close()

    internal companion object {
        /** 無線の揺れを吸う長さ。映像と音で同じだけ遅らせるので、口と声はずれない。 */
        const val DELAY_MS = 150L
    }
}

/** 映像の復号。[open] から [close] までのあいだだけスレッドと復号器を持つ。 */
internal class DecodedVideo(private val clock: PlayoutClock) : FrameSource, StreamDecoder.Listener {
    private val thread = HandlerThread("feed-video")
    private val lock = Any()

    /** 開く前に届いた形。[lock] の中で触る。 */
    private var early: VideoFormat? = null

    @Volatile
    private var handler: Handler? = null

    /** 場面から外しても、相手はつながったまま送ってくる。終わったスレッドに積もうとすると、1コマごとに苦情を書くだけの計算になる。 */
    @Volatile
    private var closed = false

    // ここから下は復号のスレッドだけで触る。
    private lateinit var decoder: StreamDecoder
    private lateinit var listener: FrameSource.Listener
    private lateinit var output: SurfaceTexture
    private var surface: Surface? = null
    private var format: VideoFormat? = null
    private var needsKeyFrame = true
    private var retryAtMs = 0L
    private var lost = false
    private val silence = Runnable { markLost() }

    /** 復号する時刻を待っている絵。復号器の受け皿は数枚しか無いので、溜めるのは復号の前にする。 */
    private val waiting = ArrayDeque<EncodedFrame>()
    private val decodeDue = Runnable { decodeDue() }

    /** 絵の時刻は [System.nanoTime] で付ける。 */
    override val usesBootTime get() = false

    override fun open(output: SurfaceTexture, request: FrameRequest, listener: FrameSource.Listener) {
        thread.start()
        val opened = Handler(thread.looper)
        opened.post {
            this.output = output
            this.listener = listener
            surface = Surface(output)
            decoder = StreamDecoder(opened, this)
            opened.postDelayed(silence, SILENCE_MS)
        }
        synchronized(lock) {
            handler = opened
            early
        }?.let(::onFormat)
    }

    /** 届いた大きさのまま復号し、合成の側で縮める。 */
    override fun update(request: FrameRequest) = Unit

    /** 受信のスレッドから。 */
    fun onFormat(format: VideoFormat) {
        if (closed) return
        val target = synchronized(lock) {
            early = format
            handler
        }
        target?.post {
            if (surface == null || this.format?.isSameAs(format) == true) return@post
            // 前の形の絵は、待っている分も出さない。
            waiting.clear()
            decoder.close()
            this.format = format
            needsKeyFrame = true
            retryAtMs = 0
        }
    }

    /** 受信のスレッドから。 */
    fun onFrame(frame: EncodedFrame) {
        if (closed) return
        handler?.post {
            if (surface == null) return@post
            waiting.addLast(frame)
            if (waiting.size == 1) decodeDue()
        }
    }

    /** 受信のスレッドから。 */
    fun onEnded() {
        if (closed) return
        synchronized(lock) { early = null }
        handler?.post {
            if (surface == null) return@post
            format = null
            waiting.clear()
            decoder.close()
            markLost()
        }
    }

    private fun decodeDue() {
        val handler = handler ?: return
        handler.removeCallbacks(decodeDue)
        while (waiting.isNotEmpty()) {
            val waitUs = clock.waitUs(waiting.first().dtsUs, SystemClock.elapsedRealtimeNanos() / 1_000)
            if (waitUs >= 1_000) {
                handler.postDelayed(decodeDue, waitUs / 1_000)
                return
            }
            decode(waiting.removeFirst())
        }
    }

    private fun decode(frame: EncodedFrame) {
        if (needsKeyFrame && !frame.isKeyFrame) return
        if (!decoder.isOpen && !openDecoder()) return
        needsKeyFrame = !decoder.queue(frame)
    }

    private fun openDecoder(): Boolean {
        val format = format ?: return false
        if (SystemClock.elapsedRealtime() < retryAtMs) return false
        output.setDefaultBufferSize(format.width, format.height)
        listener.onShape(SourceShape(format.width, format.height, followsDevice = false))
        val start = byteArrayOf(0, 0, 0, 1)
        val media = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, format.width, format.height).apply {
            setByteBuffer("csd-0", ByteBuffer.wrap(start + format.sps))
            setByteBuffer("csd-1", ByteBuffer.wrap(start + format.pps))
            setInteger(MediaFormat.KEY_PRIORITY, 0)
        }
        return decoder.open(media, surface)
    }

    override fun onOutput(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
        if (info.size == 0) {
            codec.releaseOutputBuffer(index, false)
            return
        }
        codec.releaseOutputBuffer(index, System.nanoTime())
        val handler = checkNotNull(handler)
        handler.removeCallbacks(silence)
        handler.postDelayed(silence, SILENCE_MS)
        if (lost) {
            lost = false
            listener.onProblem(null)
        }
    }

    override fun onBroken() {
        needsKeyFrame = true
        retryAtMs = SystemClock.elapsedRealtime() + RETRY_MS
        markLost()
    }

    private fun markLost() {
        handler?.removeCallbacks(silence)
        if (lost || surface == null) return
        lost = true
        listener.onProblem(EngineFailure.FEED)
    }

    override fun close(onClosed: () -> Unit) {
        closed = true
        val open = handler
        if (open == null) {
            onClosed()
            return
        }
        open.post {
            open.removeCallbacksAndMessages(null)
            decoder.close()
            surface?.release()
            surface = null
            onClosed()
            thread.quitSafely()
        }
    }

    private fun VideoFormat.isSameAs(other: VideoFormat) =
        width == other.width && height == other.height && sps.contentEquals(other.sps) && pps.contentEquals(other.pps)

    private companion object {
        /** これだけ新しい絵が出なければ、切れたとみなして絵を消す。 */
        const val SILENCE_MS = 2_000L
        const val RETRY_MS = 1_000L
    }
}

/** 音の復号。[read] が呼ばれているあいだだけ動く。 */
internal class FeedSound : FeedAudio, StreamDecoder.Listener, AutoCloseable {
    private val buffer = JitterBuffer(
        targetFrames = (EncodedFeed.DELAY_MS * AudioSpec.SAMPLE_RATE / 1_000).toInt(),
        maxFrames = AudioSpec.SAMPLE_RATE / 2,
    )
    private val thread by lazy(LazyThreadSafetyMode.NONE) { HandlerThread("feed-audio").apply { start() } }

    /** 受信のスレッドだけで触る。 */
    private var handler: Handler? = null
    private var format: AudioFormat? = null
    private var decoding = false

    @Volatile
    private var readAtMs = -READ_WITHIN_MS

    // ここから下は復号のスレッドだけで触る。
    private var decoder: StreamDecoder? = null
    private var resampler: Resampler? = null
    private var channels = 2
    private var isFloat = false
    private var retryAtMs = 0L

    override fun read(out: FloatArray) {
        readAtMs = SystemClock.elapsedRealtime()
        buffer.read(out)
    }

    @Synchronized
    fun onFormat(format: AudioFormat) {
        this.format = format
        handler?.post { decoder?.close() }
    }

    @Synchronized
    fun onFrame(frame: EncodedFrame) {
        val format = format ?: return
        val now = SystemClock.elapsedRealtime()
        if (now - readAtMs > READ_WITHIN_MS) {
            stop()
            return
        }
        decoding = true
        val target = handler ?: Handler(thread.looper).also { handler = it }
        target.post {
            val open = decoder ?: StreamDecoder(target, this).also { decoder = it }
            if (!open.isOpen && (SystemClock.elapsedRealtime() < retryAtMs || !open.open(format.toMedia(), null))) return@post
            open.queue(frame)
        }
    }

    @Synchronized
    fun onEnded() {
        format = null
        stop()
        buffer.clear()
    }

    private fun stop() {
        if (!decoding) return
        decoding = false
        handler?.post { decoder?.close() }
    }

    private fun AudioFormat.toMedia() = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, sampleRate, channels).apply {
        setByteBuffer("csd-0", ByteBuffer.wrap(asc))
    }

    override fun onFormat(format: MediaFormat) {
        channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        isFloat = format.getInteger(MediaFormat.KEY_PCM_ENCODING, PcmFormat.ENCODING_PCM_16BIT) == PcmFormat.ENCODING_PCM_FLOAT
        resampler = Resampler(format.getInteger(MediaFormat.KEY_SAMPLE_RATE), channels)
    }

    override fun onOutput(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
        val samples = checkNotNull(codec.getOutputBuffer(index)).floats(info, isFloat)
        codec.releaseOutputBuffer(index, false)
        val stereo = resampler?.process(samples, samples.size / channels) ?: return
        buffer.write(stereo, stereo.size / 2)
    }

    override fun onBroken() {
        retryAtMs = SystemClock.elapsedRealtime() + RETRY_MS
    }

    @Synchronized
    override fun close() {
        onEnded()
        if (handler != null) thread.quitSafely()
    }

    private companion object {
        const val READ_WITHIN_MS = 1_000L
        const val RETRY_MS = 1_000L
    }
}

private fun ByteBuffer.floats(info: MediaCodec.BufferInfo, isFloat: Boolean): FloatArray {
    position(info.offset).limit(info.offset + info.size)
    val data = slice().order(ByteOrder.nativeOrder())
    return if (isFloat) {
        FloatArray(info.size / 4).also { data.asFloatBuffer().get(it) }
    } else {
        val shorts = data.asShortBuffer()
        FloatArray(info.size / 2) { shorts.get(it) / 32_768f }
    }
}
