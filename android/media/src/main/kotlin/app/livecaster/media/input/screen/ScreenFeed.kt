package app.livecaster.media.input.screen

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.SurfaceTexture
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Process
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display
import android.view.Surface
import app.livecaster.media.EngineFailure
import app.livecaster.media.audio.AudioSpec
import app.livecaster.media.gl.SourceShape
import app.livecaster.media.input.FeedAudio
import app.livecaster.media.input.FeedInput
import app.livecaster.media.input.FrameRequest
import app.livecaster.media.input.FrameSource
import app.livecaster.media.input.feed.JitterBuffer

/**
 * この端末の画面と音（F-20）。利用者が1回許可するごとに1つ作る。
 *
 * OS は、1回の許可で画面を1度しか写させない（Android 14 から）。場面から外して戻しても許可を求め直さずに済むように、
 * 写す先だけを付け替え、[close] まで同じものを使い続ける。写す先が無いあいだ、OS は画面を写さない。
 */
class ScreenFeed private constructor(
    private val projection: MediaProjection,
    private val displays: DisplayManager,
    private val densityDpi: Int,
    private val onStopped: () -> Unit,
) : FeedInput, AutoCloseable {
    private val thread = HandlerThread("screen").apply { start() }
    private val handler = Handler(thread.looper)

    // ここから下は screen のスレッドだけで触る。
    private var shown: ScreenVideo? = null
    private var virtual: VirtualDisplay? = null

    /** 相手が1つのアプリだけを選んだときの、そのアプリの大きさ。 */
    private var contentSize: Pair<Int, Int>? = null
    private var visible = true
    private var stopped = false

    private val stops = object : MediaProjection.Callback() {
        /** 利用者が状態バーから止めた・画面を閉じた・ほかのアプリが写し始めた。 */
        override fun onStop() {
            if (stopped) return
            end()
            onStopped()
        }

        override fun onCapturedContentResize(width: Int, height: Int) {
            contentSize = width to height
            shown?.resize()
        }

        override fun onCapturedContentVisibilityChanged(isVisible: Boolean) {
            visible = isVisible
            shown?.tellVisible()
        }
    }

    private val rotations = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = Unit

        override fun onDisplayRemoved(displayId: Int) = Unit

        override fun onDisplayChanged(displayId: Int) {
            if (displayId == Display.DEFAULT_DISPLAY) shown?.resize()
        }
    }

    init {
        projection.registerCallback(stops, handler)
        displays.registerDisplayListener(rotations, handler)
    }

    private var record: AudioRecord? = null

    override var audio: FeedAudio? = null
        private set

    override fun createVideo(): FrameSource = ScreenVideo()

    /** 写す元の、いまの向きでの大きさ。 */
    private fun screenSize(): Pair<Int, Int> {
        contentSize?.let { return it }
        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION") // 画面を持たないところから、ほかのアプリも含めた画面全体の大きさを読むには、これしかない。
        displays.getDisplay(Display.DEFAULT_DISPLAY)?.getRealMetrics(metrics)
        return if (metrics.widthPixels > 0) metrics.widthPixels to metrics.heightPixels else 1080 to 1920
    }

    private fun show(video: ScreenVideo, surface: Surface, size: Pair<Int, Int>) {
        val display = virtual
        if (display != null) {
            display.resize(size.first, size.second, densityDpi)
            display.surface = surface
        } else {
            virtual = projection.createVirtualDisplay(
                "live-caster",
                size.first,
                size.second,
                densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                surface,
                null,
                handler,
            )
        }
        shown = video
    }

    private fun hide(video: ScreenVideo) {
        if (shown !== video) return
        shown = null
        virtual?.surface = null
    }

    /** [audio] を用意する。端末や相手のアプリが許さなければ、音は無しで続ける。 */
    @SuppressLint("MissingPermission")
    private fun openAudio() {
        try {
            val capture = AudioPlaybackCaptureConfiguration.Builder(projection)
                .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                .addMatchingUsage(AudioAttributes.USAGE_GAME)
                .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                // このアプリの BGM は、混ぜる前の音をもう使っている。
                .excludeUid(Process.myUid())
                .build()
            val opened = AudioRecord.Builder()
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
                        .setSampleRate(AudioSpec.SAMPLE_RATE)
                        .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
                        .build(),
                )
                .setBufferSizeInBytes(AudioSpec.SAMPLE_RATE * BYTES_PER_FRAME / 4)
                .setAudioPlaybackCaptureConfig(capture)
                .build()
            opened.startRecording()
            record = opened
            audio = CapturedAudio(opened)
        } catch (e: UnsupportedOperationException) {
            Log.w(TAG, "端末の音を取れない", e)
        } catch (e: IllegalStateException) {
            Log.w(TAG, "端末の音を取れない", e)
        } catch (e: SecurityException) {
            Log.w(TAG, "端末の音を取れない", e)
        }
    }

    private fun end() {
        stopped = true
        displays.unregisterDisplayListener(rotations)
        shown?.tellLost()
        virtual?.release()
        virtual = null
        record?.release()
        projection.unregisterCallback(stops)
        projection.stop()
    }

    /** 先に [app.livecaster.media.LiveEngine.setFeed] で外しておく。 */
    override fun close() {
        handler.post {
            if (!stopped) end()
            thread.quitSafely()
        }
    }

    /** 場面に出しているあいだの1本。 */
    private inner class ScreenVideo : FrameSource {
        private var output: SurfaceTexture? = null
        private var surface: Surface? = null
        private var listener: FrameSource.Listener? = null
        private var shortSide = 0
        private var size = 0 to 0

        override val usesBootTime get() = false

        override fun open(output: SurfaceTexture, request: FrameRequest, listener: FrameSource.Listener) = run {
            this.output = output
            this.listener = listener
            shortSide = request.shortSide
            val target = Surface(output).also { surface = it }
            if (stopped) {
                tellLost()
                return@run
            }
            applySize()
            try {
                show(this, target, size)
                tellVisible()
            } catch (e: SecurityException) {
                // 許可が切れていた。
                Log.w(TAG, "画面を写せない", e)
                tellLost()
            } catch (e: IllegalStateException) {
                Log.w(TAG, "画面を写せない", e)
                tellLost()
            }
        }

        override fun update(request: FrameRequest) = run {
            if (shortSide == request.shortSide) return@run
            shortSide = request.shortSide
            resize()
        }

        fun resize() {
            val before = size
            if (surface == null || stopped) return
            applySize()
            if (size != before) virtual?.resize(size.first, size.second, densityDpi)
        }

        private fun applySize() {
            val (width, height) = screenSize()
            size = captureSize(width, height, shortSide)
            output?.setDefaultBufferSize(size.first, size.second)
            listener?.onShape(SourceShape(size.first, size.second, followsDevice = false))
        }

        /** 選んだアプリが見えていないあいだ、最後の画を出し続けない。 */
        fun tellVisible() {
            listener?.onProblem(if (visible) null else EngineFailure.FEED)
        }

        fun tellLost() {
            listener?.onProblem(EngineFailure.FEED)
        }

        override fun close(onClosed: () -> Unit) {
            val posted = handler.post {
                hide(this)
                surface?.release()
                surface = null
                output = null
                listener = null
                onClosed()
            }
            // もう全部を片づけたあと。
            if (!posted) onClosed()
        }

        private fun run(block: () -> Unit) {
            handler.post(block)
        }
    }

    companion object {
        private const val TAG = "ScreenFeed"
        private const val BYTES_PER_FRAME = 8

        /** 許可を求める画面。単独のアプリだけを選ぶこともできる。 */
        fun permissionIntent(context: Context): Intent = context.getSystemService(MediaProjectionManager::class.java).createScreenCaptureIntent()

        /**
         * 許可の結果から始める。先に、画面の取り込みの種類（mediaProjection）を付けた前面サービスを動かしておく。
         *
         * @param onStopped OS か利用者が止めた。もう使えないので、許可をもらい直す。[close] では呼ばれない。
         * @return 許可が無い・OS に断られたら null。
         */
        fun open(context: Context, resultCode: Int, data: Intent?, withAudio: Boolean, onStopped: () -> Unit): ScreenFeed? {
            if (resultCode != Activity.RESULT_OK || data == null) return null
            val projection = try {
                context.getSystemService(MediaProjectionManager::class.java).getMediaProjection(resultCode, data)
            } catch (e: SecurityException) {
                Log.w(TAG, "画面の取り込みを断られた", e)
                null
            } ?: return null
            return ScreenFeed(
                projection,
                context.getSystemService(DisplayManager::class.java),
                context.resources.configuration.densityDpi,
                onStopped,
            ).also { if (withAudio) it.openAudio() }
        }
    }
}

/** 音のスレッドから読む。届いている分だけを待たずに取り、少し溜めてから出す。 */
private class CapturedAudio(private val record: AudioRecord) : FeedAudio {
    private val chunk = FloatArray(AudioSpec.BLOCK * 2)
    private val buffer = JitterBuffer(targetFrames = AudioSpec.SAMPLE_RATE / 25, maxFrames = AudioSpec.SAMPLE_RATE / 5)

    override fun read(out: FloatArray) {
        while (true) {
            val count = record.read(chunk, 0, chunk.size, AudioRecord.READ_NON_BLOCKING)
            if (count > 0) buffer.write(chunk, count / 2)
            if (count < chunk.size) break
        }
        buffer.read(out)
    }
}
