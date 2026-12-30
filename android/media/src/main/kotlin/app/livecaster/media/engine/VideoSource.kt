package app.livecaster.media.engine

import android.graphics.SurfaceTexture
import android.os.Handler
import android.os.SystemClock
import app.livecaster.core.scene.CameraFacing
import app.livecaster.media.EngineFailure
import app.livecaster.media.gl.GlApi
import app.livecaster.media.gl.GlException
import app.livecaster.media.gl.SourceShape
import app.livecaster.media.input.FrameRequest
import app.livecaster.media.input.FrameSource
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * 映像の元（カメラ1台、または外からの映像1つ）の絵の受け取り。GL のスレッドだけから使う。
 *
 * [stop] のあともテクスチャは残る。前後を切り替えて次のカメラが開くまで、最後の画を出し続けるため（F-04）。
 */
internal class VideoSource(
    /** 外からの映像なら null。 */
    val facing: CameraFacing?,
    private val gl: GlApi,
    private val glHandler: Handler,
    /** 届いた知らせを数えるだけの、GL とは別のスレッド。 */
    signalHandler: Handler,
    private val source: FrameSource,
    /** GL のスレッドで行う。GPU の失敗は、渡した先が受け止める。 */
    private val onGl: (() -> Unit) -> Unit,
    private val onFrame: (VideoSource, timestampNs: Long, skipped: Int) -> Unit,
    private val onProblem: (VideoSource, EngineFailure?) -> Unit,
) {
    val texture = gl.createTexture(external = true)
    val matrix = FloatArray(16)
    private val stream = SurfaceTexture(texture)
    private val clock = SourceClock(source.usesBootTime)
    private val pending = AtomicInteger()
    private val scheduled = AtomicBoolean()
    private val users = AtomicInteger(2)
    private var running = true
    private var disposed = false

    var shape: SourceShape? = null
        private set
    var hasImage = false
        private set
    val latencyNs get() = clock.latencyNs

    init {
        // GL が遅れたときに知らせが何通も溜まると、遅れたまま全部を描いてしまう。1通にまとめ、いちばん新しい絵だけを使う。
        stream.setOnFrameAvailableListener({
            pending.incrementAndGet()
            if (scheduled.compareAndSet(false, true)) onGl(::receive)
        }, signalHandler)
    }

    private val listener = object : FrameSource.Listener {
        override fun onShape(shape: SourceShape) {
            glHandler.post { this@VideoSource.shape = shape }
        }

        override fun onProblem(failure: EngineFailure?) {
            glHandler.post { if (running) onProblem(this@VideoSource, failure) }
        }
    }

    fun open(request: FrameRequest) = source.open(stream, request, listener)

    fun update(request: FrameRequest) = source.update(request)

    /** 開いているのに絵が来ない。カメラを開き直させる。 */
    fun restart() = source.restart()

    /** @throws GlException GPU の側が失われていて、絵を受け取れない。 */
    private fun receive() {
        scheduled.set(false)
        val count = pending.getAndSet(0)
        if (disposed || !running || count == 0) return
        stream.takeImages(count)
        stream.getTransformMatrix(matrix)
        if (shape == null) return
        hasImage = true
        val at = clock.toBootTime(stream.timestamp, SystemClock.elapsedRealtimeNanos(), System.nanoTime())
        onFrame(this, at, count - 1)
    }

    /** カメラを放す。最後の画は残す。 */
    fun stop() {
        if (!running) return
        running = false
        source.close(::releaseWhenUnused)
    }

    /** カメラが放し終え、こちらも要らなくなったときに、受け皿を捨てる。先に捨てると、カメラの側が書き込みで失敗する。 */
    private fun releaseWhenUnused() {
        if (users.decrementAndGet() == 0) stream.release()
    }

    fun dispose() {
        if (disposed) return
        stop()
        disposed = true
        stream.setOnFrameAvailableListener(null)
        try {
            gl.deleteTexture(texture)
        } finally {
            releaseWhenUnused()
        }
    }
}

/** 届いている [count] 枚を順に受け取り、いちばん新しい絵にする。 */
internal fun SurfaceTexture.takeImages(count: Int) {
    try {
        repeat(count) { updateTexImage() }
    } catch (e: IllegalStateException) {
        // GPU の文脈が失われると、GL の誤りではなくこの例外で届く。
        throw GlException("updateTexImage", e)
    }
}
