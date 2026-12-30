package app.livecaster.media

import android.content.Context
import android.os.SystemClock
import android.util.Log
import android.view.Surface
import app.livecaster.core.Clock
import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.OptionalLoad
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.control.allows
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.OverlayContent
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCodec
import app.livecaster.media.audio.AudioEngine
import app.livecaster.media.encode.SinkHub
import app.livecaster.media.engine.ProblemBoard
import app.livecaster.media.engine.StallDetector
import app.livecaster.media.engine.VideoPipeline
import app.livecaster.media.engine.VideoSettings
import app.livecaster.media.engine.WidgetFactory
import app.livecaster.media.input.DeviceInputs
import app.livecaster.media.input.FeedAudio
import app.livecaster.media.input.FeedInput
import app.livecaster.media.input.MediaInputs
import app.livecaster.media.overlay.WebWidget
import app.livecaster.media.record.Recorder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File

/**
 * [LiveEngine] の本体。
 *
 * ここは、準備・開始・終了の順番と、値の受け渡しだけを受け持つ。映像は [VideoPipeline]、音は [AudioEngine]、
 * 配るのは [SinkHub]、録画は [Recorder] が、それぞれ自分のスレッドで動く。
 */
class DefaultLiveEngine internal constructor(
    context: Context,
    private val assets: AssetResolver,
    private val inputs: MediaInputs,
    private val clock: Clock,
    private val widgetFactory: WidgetFactory,
) : LiveEngine {
    /** [inputs] を [app.livecaster.media.input.SyntheticInputs] に替えると、カメラの代わりに生成した絵やファイルで動く。 */
    constructor(
        context: Context,
        assets: AssetResolver,
        inputs: MediaInputs = DeviceInputs(context),
    ) : this(
        context,
        assets,
        inputs,
        BootClock,
        { ctx, page, surface -> WebWidget(ctx, page, surface).also { it.open(SceneCodec.MAX_WIDGET_FPS) } },
    )

    private val context = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    /** 準備・開始・終了・解放を1つずつ行う。 */
    private val lifecycle = Mutex()

    private val stateFlow = MutableStateFlow<EngineState>(EngineState.Idle)
    private val statsFlow = MutableStateFlow(EngineStats())
    private val recordingFlow = MutableStateFlow<RecordingState>(RecordingState.Off)
    private val insetFlow = MutableStateFlow(InsetState())
    private val board = ProblemBoard()

    override val state: StateFlow<EngineState> = stateFlow.asStateFlow()
    override val problems: StateFlow<EngineProblems> = board.problems
    override val stats: StateFlow<EngineStats> = statsFlow.asStateFlow()
    override val recording: StateFlow<RecordingState> = recordingFlow.asStateFlow()
    override val inset: StateFlow<InsetState> = insetFlow.asStateFlow()
    override val capabilities: EngineCapabilities get() = inputs.capabilities
    override val microphones: StateFlow<List<MicDevice>> =
        inputs.microphones.stateIn(scope, SharingStarted.WhileSubscribed(), emptyList())

    private val hub = SinkHub(requestKeyFrame = ::requestKeyFrame)

    /** 下の値と、部品の付け外しを守る。中で待たない。 */
    private val lock = Any()
    private var settings = VideoSettings(
        scene = Scene(id = "default", name = ""),
        overlay = OverlayContent(),
        effects = EffectSettings(),
        controls = CameraControls(),
        quality = INITIAL_QUALITY,
    )
    private var audioControls = AudioControls()
    private var micTap: MicTap? = null
    private var playlistAudio: FeedAudio? = null
    private var previewTarget: Triple<Surface, Int, Int>? = null
    private var config: EngineConfig? = null
    private var recorder: Recorder? = null

    @Volatile
    private var video: VideoPipeline? = null

    @Volatile
    private var audio: AudioEngine? = null
    private var statsJob: Job? = null

    override suspend fun prepare(config: EngineConfig) = lifecycle.withLock {
        check(stateFlow.value is EngineState.Idle) { "先に release する" }
        stateFlow.value = EngineState.Preparing
        board.clear()
        if (!inputs.hasPermission()) {
            stateFlow.value = EngineState.Failed(EngineFailure.PERMISSION)
            return@withLock
        }
        val pipeline = synchronized(lock) {
            this.config = config
            settings = settings.copy(quality = config.quality)
            VideoPipeline(
                context,
                inputs,
                assets,
                clock,
                config,
                hub,
                widgetFactory,
                videoListener,
                settings,
            ).also { created ->
                video = created
                previewTarget?.let { (surface, width, height) -> created.attachPreview(surface, width, height) }
            }
        }
        synchronized(lock) {
            audio = AudioEngine(context, inputs.createMic(), audioListener).also {
                it.controls = audioControls
                it.feeds = settings.feeds.audio()
                it.micTap = micTap
                it.playlist = playlistAudio
                it.allowsNoiseReduction = settings.quality.thermalLevel.allows(OptionalLoad.NOISE_REDUCTION)
            }
        }
        val failure = pipeline.awaitReady()
        if (failure != null) {
            closeParts()
            stateFlow.value = EngineState.Failed(failure)
            return@withLock
        }
        // 開いている途中に GPU が失敗していれば、Failed のまま。
        if (stateFlow.compareAndSet(EngineState.Preparing, EngineState.Ready)) statsJob = scope.launch { reportStats(pipeline) }
    }

    override suspend fun release() = lifecycle.withLock {
        // 途中でやめると、カメラを握ったままの部品がどこからも片づけられなくなる。
        withContext(NonCancellable) {
            stopLocked()
            closeParts()
            stateFlow.value = EngineState.Idle
        }
    }

    private suspend fun closeParts() = withContext(NonCancellable) {
        statsJob?.cancel()
        statsJob = null
        statsFlow.value = EngineStats()
        val (oldVideo, oldAudio) = synchronized(lock) {
            (video to audio).also {
                video = null
                audio = null
            }
        }
        withContext(Dispatchers.IO) { oldAudio?.close() }
        oldVideo?.close()
        board.clear()
        insetFlow.value = InsetState()
    }

    override fun attachPreview(surface: Surface, width: Int, height: Int) = synchronized(lock) {
        previewTarget = Triple(surface, width, height)
        video?.attachPreview(surface, width, height) ?: Unit
    }

    override fun detachPreview(surface: Surface) {
        val pipeline = synchronized(lock) {
            if (previewTarget?.first !== surface) return
            previewTarget = null
            video
        }
        pipeline?.detachPreview()
    }

    override fun addSink(sink: EncodedFrameSink) = hub.add(sink)

    override fun removeSink(sink: EncodedFrameSink) = hub.remove(sink)

    override suspend fun start() = lifecycle.withLock {
        if (stateFlow.value is EngineState.Failed) return@withLock
        check(stateFlow.value is EngineState.Ready) { "準備ができていない" }
        val pipeline = checkNotNull(video)
        val current = checkNotNull(synchronized(lock) { config })
        hub.reset()
        val startNs = SystemClock.elapsedRealtimeNanos()
        audio?.startEncoding(startNs, current.audioBitrateKbps)
        if (pipeline.startEncoding(startNs, current.keyFrameIntervalSec)) {
            stateFlow.compareAndSet(EngineState.Ready, EngineState.Running(startNs / 1_000_000))
        } else {
            audio?.stopEncoding()
            stateFlow.compareAndSet(EngineState.Ready, EngineState.Failed(EngineFailure.ENCODER))
        }
        Unit
    }

    override suspend fun stop() = lifecycle.withLock { withContext(NonCancellable) { stopLocked() } }

    private suspend fun stopLocked() {
        val wasRunning = stateFlow.value is EngineState.Running
        // Failed から片づけるときも、録画は閉じて残す。
        video?.stopEncoding()
        audio?.stopEncoding()
        finishRecording()
        hub.reset()
        if (wasRunning) stateFlow.update { if (it is EngineState.Running) EngineState.Ready else it }
    }

    override fun setScene(scene: Scene) = change { copy(scene = scene) }

    override fun setOverlay(content: OverlayContent) = change { copy(overlay = content) }

    override fun setFeed(source: FeedSource, input: FeedInput?) = synchronized(lock) {
        change { copy(feeds = if (input == null) feeds - source else feeds + (source to input)) }
        audio?.feeds = settings.feeds.audio()
    }

    private fun Map<FeedSource, FeedInput>.audio() = mapNotNull { (source, input) -> input.audio?.let { source to it } }.toMap()

    override fun setMicTap(tap: MicTap?) = synchronized(lock) {
        micTap = tap
        audio?.micTap = tap
    }

    override fun setEffects(effects: EffectSettings) = change { copy(effects = effects) }

    override fun setCameraControls(controls: CameraControls) = change { copy(controls = controls) }

    override fun refreshInset() {
        video?.refreshInset()
    }

    override fun applyQuality(quality: QualityState) = synchronized(lock) {
        change { copy(quality = quality) }
        audio?.allowsNoiseReduction = quality.thermalLevel.allows(OptionalLoad.NOISE_REDUCTION)
        Unit
    }

    /** 渡す順番が入れ替わらないよう、鍵の中で送る（送るだけで待たない）。 */
    private inline fun change(edit: VideoSettings.() -> VideoSettings) = synchronized(lock) {
        settings = settings.edit()
        video?.update(settings) ?: Unit
    }

    override fun setAudioControls(controls: AudioControls) = synchronized(lock) {
        audioControls = controls
        audio?.controls = controls
    }

    override fun requestKeyFrame() {
        video?.requestKeyFrame()
    }

    // --- 録画 ---

    override fun startRecording(config: RecordingConfig) = synchronized(lock) {
        if (recorder != null) return@synchronized
        if (stateFlow.value !is EngineState.Running) {
            Log.w(TAG, "配信していないので録画を始めない")
            recordingFlow.value = RecordingState.Finished(emptyList(), RecordingFailure.WRITE_ERROR)
            return@synchronized
        }
        val created = Recorder(config, clock) { now -> onRecordingState(now) }
        recorder = created
        hub.add(created)
    }

    private fun onRecordingState(now: RecordingState) {
        recordingFlow.value = now
        if (now is RecordingState.Finished) {
            val ended = synchronized(lock) { recorder.also { recorder = null } }
            ended?.let(hub::remove)
        }
    }

    override suspend fun stopRecording() = finishRecording()

    private suspend fun finishRecording() {
        val current = synchronized(lock) { recorder } ?: return
        hub.remove(current)
        current.stop()
        withContext(Dispatchers.IO) { current.join() }
    }

    // --- 部品からの知らせ ---

    private val videoListener = object : VideoPipeline.Listener {
        override fun onVideoProblem(place: String, failure: EngineFailure?) = board.set(place, failure)

        override fun onVideoFatal(failure: EngineFailure) {
            stateFlow.value = EngineState.Failed(failure)
            synchronized(lock) { recorder }?.stop()
        }

        override fun onAlertSound(file: File, volume: Float) {
            audio?.playAlert(file, volume)
        }

        override fun onPlaylistAudio(audio: FeedAudio?) = synchronized(lock) {
            playlistAudio = audio
            this@DefaultLiveEngine.audio?.playlist = audio
        }

        override fun onInset(state: InsetState) {
            insetFlow.value = state
        }

        override fun onVideoReduced() = statsFlow.update { it.copy(reducedVideo = true) }
    }

    private val audioListener = object : AudioEngine.Listener {
        override fun onAudioFormat(format: AudioFormat) = hub.onAudioFormat(format)

        override fun onAudioFrame(frame: EncodedFrame) = hub.onFrame(frame)

        override fun onAudioProblem(failure: EngineFailure, active: Boolean) =
            board.set("audio-$failure", failure.takeIf { active })

        override fun onBgmAvailable(available: Boolean) = statsFlow.update { it.copy(bgmFailed = !available) }
    }

    /** 1秒ごとの数を作る。 */
    private suspend fun reportStats(pipeline: VideoPipeline) {
        var lastNs = System.nanoTime()
        var lastCaptured = pipeline.captured.get()
        var lastEncoded = pipeline.encoded.get()
        var droppedBase = pipeline.dropped.get()
        var running = false
        val stall = StallDetector(ENCODER_STALL_MS)
        while (true) {
            delay(1_000)
            val nowRunning = stateFlow.value is EngineState.Running
            if (nowRunning && !running) {
                droppedBase = pipeline.dropped.get()
                pipeline.composeTime.clear()
            }
            running = nowRunning
            // カメラが止まっていても画は描き続ける作りなので、1枚も出てこないのは GPU か符号化器が固まったとき。
            // 失敗の知らせが来ない固まり方は、ここで見つけないと、止まった配信がいつまでも続く。
            if (!nowRunning) {
                stall.reset()
            } else if (stall.isStalled(pipeline.encoded.get(), clock.monotonicMs())) {
                Log.e(TAG, "符号化が止まったまま動かない")
                // 同時に終えられていたら、終わった方を残す。
                val now = stateFlow.value
                if (now is EngineState.Running && stateFlow.compareAndSet(now, EngineState.Failed(EngineFailure.ENCODER))) {
                    synchronized(lock) { recorder }?.stop()
                }
                return
            }
            val nowNs = System.nanoTime()
            val seconds = (nowNs - lastNs) / 1e9f
            val captured = pipeline.captured.get()
            val encoded = pipeline.encoded.get()
            val dropped = pipeline.dropped.get() - droppedBase
            val capturedFps = (captured - lastCaptured) / seconds
            val encodedFps = (encoded - lastEncoded) / seconds
            statsFlow.update {
                it.copy(
                    capturedFps = capturedFps,
                    encodedFps = encodedFps,
                    droppedFrames = dropped,
                    composeMsP95 = pipeline.composeTime.p95(),
                    micPeak = audio?.micPeak ?: 0f,
                )
            }
            lastNs = nowNs
            lastCaptured = captured
            lastEncoded = encoded
        }
    }

    override fun close() {
        runBlocking { release() }
        scope.cancel()
    }

    private companion object {
        const val TAG = "LiveEngine"

        /** 符号化器の作り直し（続けて失敗しても3秒ほど）と取り違えない長さ。 */
        const val ENCODER_STALL_MS = 8_000L

        /** [prepare] で [EngineConfig.quality] に置き換わる。 */
        val INITIAL_QUALITY = QualityState(
            thermalLevel = ThermalLevel.NORMAL,
            resolution = Resolution.P1080,
            fps = 30,
            videoBitrateKbps = 6_000,
            widgetFps = SceneCodec.MAX_WIDGET_FPS,
            beauty = BeautyCap.FULL,
            preview = PreviewMode.FULL,
        )
    }
}

/** 端末の時計。消灯中も進む。 */
internal object BootClock : Clock {
    override fun monotonicMs(): Long = SystemClock.elapsedRealtime()

    override fun epochMs(): Long = System.currentTimeMillis()
}
