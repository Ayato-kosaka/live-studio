package app.livecaster.fake

import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.view.Surface
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.Resolution
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.OverlayContent
import app.livecaster.core.scene.Scene
import app.livecaster.media.AudioControls
import app.livecaster.media.CameraCapabilities
import app.livecaster.media.CameraControls
import app.livecaster.media.EngineCapabilities
import app.livecaster.media.EngineConfig
import app.livecaster.media.EngineFailure
import app.livecaster.media.EngineProblems
import app.livecaster.media.EngineState
import app.livecaster.media.EngineStats
import app.livecaster.media.InsetMode
import app.livecaster.media.InsetState
import app.livecaster.media.LiveEngine
import app.livecaster.media.ManualExposureRange
import app.livecaster.media.MicDevice
import app.livecaster.media.MicTap
import app.livecaster.media.RecordingConfig
import app.livecaster.media.RecordingState
import app.livecaster.media.VideoMode
import app.livecaster.media.WhiteBalance
import app.livecaster.core.Clock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.File
import kotlin.math.sin
import app.livecaster.media.input.FeedInput

/** 画面を作る・試すための、カメラを使わない仮の実装（debug だけ）。 */
class FakeEngine(
    private val clock: Clock,
    private val scope: CoroutineScope,
    override var capabilities: EngineCapabilities = DEFAULT_CAPABILITIES,
) : LiveEngine {
    override val state = MutableStateFlow<EngineState>(EngineState.Idle)
    override val problems = MutableStateFlow(EngineProblems())
    override val stats = MutableStateFlow(EngineStats())
    override val recording = MutableStateFlow<RecordingState>(RecordingState.Off)

    override val microphones = MutableStateFlow(listOf(MicDevice("built-in", MicDevice.Kind.BUILT_IN, "")))

    /** 試験で、次の準備を失敗させる。 */
    var nextPrepareFailure: EngineFailure? = null

    /** 始めた直後に、これから何回失敗するか。 */
    var failuresAfterStart = 0
    var config: EngineConfig? = null
        private set
    var scene: Scene? = null
        private set
    var overlay = OverlayContent()
        private set
    var effects = EffectSettings()
        private set
    var camera = CameraControls()
        private set
    var audio = AudioControls()
        private set
    var quality: QualityState? = null
        private set
    val sinks = mutableListOf<EncodedFrameSink>()
    private var preview: Job? = null
    private var shownOn: Surface? = null

    /** 準備の途中で起きること。 */
    var whilePreparing: suspend () -> Unit = { }

    override suspend fun prepare(config: EngineConfig) {
        state.value = EngineState.Preparing
        whilePreparing()
        this.config = config
        quality = config.quality
        val failure = nextPrepareFailure
        nextPrepareFailure = null
        state.value = if (failure == null) EngineState.Ready else EngineState.Failed(failure)
    }

    override suspend fun release() {
        stop()
        state.value = EngineState.Idle
    }

    override fun attachPreview(surface: Surface, width: Int, height: Int) {
        preview?.cancel()
        shownOn = surface
        preview = scope.launch {
            val paint = Paint()
            while (isActive && surface.isValid) {
                val shift = sin(clock.monotonicMs() / 2_000.0).toFloat() * height / 4
                paint.shader = LinearGradient(
                    0f, shift, width.toFloat(), height + shift,
                    intArrayOf(Color.rgb(38, 70, 83), Color.rgb(42, 157, 143), Color.rgb(233, 196, 106)),
                    null, Shader.TileMode.MIRROR,
                )
                val canvas = surface.lockCanvas(null)
                canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), paint)
                surface.unlockCanvasAndPost(canvas)
                delay(100)
            }
        }
    }

    override fun detachPreview(surface: Surface) {
        if (surface === shownOn) close()
    }

    override fun addSink(sink: EncodedFrameSink) {
        sinks += sink
    }

    override fun removeSink(sink: EncodedFrameSink) {
        sinks -= sink
    }

    /** 始めるときに、あと何回思わぬ失敗をするか。 */
    var breaksOnStart = 0

    override suspend fun start() {
        if (state.value is EngineState.Failed) return
        check(state.value == EngineState.Ready)
        if (breaksOnStart > 0) {
            breaksOnStart--
            throw IllegalStateException("部品の失敗")
        }
        if (failuresAfterStart > 0) {
            failuresAfterStart--
            state.value = EngineState.Failed(EngineFailure.GPU)
            return
        }
        state.value = EngineState.Running(clock.monotonicMs())
    }

    /** 次に止めるときに、思わぬ失敗をする。 */
    var breaksOnStop = false

    override suspend fun stop() {
        if (breaksOnStop) {
            breaksOnStop = false
            throw IllegalStateException("部品の失敗")
        }
        if (state.value !is EngineState.Running) return
        stopRecording()
        state.value = EngineState.Ready
    }

    override fun setScene(scene: Scene) {
        this.scene = scene
        val hasPip = scene.layers.any { it is Layer.CameraPip && it.visible }
        if (!hasPip) inset.value = InsetState() else if (inset.value.mode == InsetMode.OFF) inset.value = InsetState(InsetMode.MOVING, mainFps = 30, pipFps = 15)
    }

    override fun setOverlay(content: OverlayContent) {
        overlay = content
    }

    val feeds = mutableMapOf<FeedSource, FeedInput>()

    override fun setFeed(source: FeedSource, input: FeedInput?) {
        if (input == null) feeds -= source else feeds[source] = input
    }

    var micTap: MicTap? = null
        private set

    override fun setMicTap(tap: MicTap?) {
        micTap = tap
    }

    override fun setEffects(effects: EffectSettings) {
        this.effects = effects
    }

    override fun setCameraControls(controls: CameraControls) {
        camera = controls
    }

    override val inset = MutableStateFlow(InsetState())

    var insetRefreshes = 0
        private set

    override fun refreshInset() {
        insetRefreshes++
    }

    var insetRechecks = 0
        private set

    override fun recheckInset() {
        insetRechecks++
    }

    override fun setAudioControls(controls: AudioControls) {
        audio = controls
    }

    override fun applyQuality(quality: QualityState) {
        this.quality = quality
    }

    override fun requestKeyFrame() = Unit

    override fun startRecording(config: RecordingConfig) {
        recording.value = RecordingState.On(clock.monotonicMs(), bytes = 0, part = 1, remainingSec = 3 * 3600)
        recordingFile = File(config.directory, "recording-1.mp4")
    }

    private var recordingFile: File? = null

    override suspend fun stopRecording() {
        if (recording.value is RecordingState.On) recording.value = RecordingState.Finished(listOfNotNull(recordingFile))
    }

    override fun close() {
        preview?.cancel()
        preview = null
    }

    companion object {
        val DEFAULT_CAPABILITIES = EngineCapabilities(
            cameras = listOf(
                CameraCapabilities(CameraFacing.BACK, 0.5f, 8f, -2f, 2f, hasTorch = true, hasStabilization = true, maxFps = 60,
                    hasFocusPoint = true, manualExposure = ManualExposureRange(50..3_200, 100_000L..33_000_000L), whiteBalances = WhiteBalance.entries.toSet()),
                CameraCapabilities(CameraFacing.FRONT, 1f, 4f, -2f, 2f, hasTorch = false, hasStabilization = false),
            ),
            frontAndBackTogether = true,
            videoModes = VideoCodec.entries.flatMap { codec -> Resolution.entries.flatMap { size -> listOf(30, 60).map { VideoMode(codec, size, it) } } }.toSet(),
        )
    }
}
