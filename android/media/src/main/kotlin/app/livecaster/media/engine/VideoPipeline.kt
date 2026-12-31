package app.livecaster.media.engine

import android.content.Context
import android.hardware.display.DisplayManager
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.view.Display
import android.view.Surface
import app.livecaster.core.Clock
import app.livecaster.core.control.OptionalLoad
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.allows
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.OverlayContent
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.TextMotion
import app.livecaster.media.AssetResolver
import app.livecaster.media.CameraControls
import app.livecaster.media.EngineConfig
import app.livecaster.media.EngineFailure
import app.livecaster.media.FocusPoint
import app.livecaster.media.InsetState
import app.livecaster.media.camera.CameraPlan
import app.livecaster.media.encode.SinkHub
import app.livecaster.media.encode.VideoEncoder
import app.livecaster.media.encode.VideoSpec
import app.livecaster.media.face.FaceLook
import app.livecaster.media.gl.AndroidGl
import app.livecaster.media.gl.ColorAdjust
import app.livecaster.media.gl.ColorStage
import app.livecaster.media.gl.Compositor
import app.livecaster.media.gl.ContentRect
import app.livecaster.media.gl.DrawItem
import app.livecaster.media.gl.EglCore
import app.livecaster.media.gl.Geometry
import app.livecaster.media.gl.GlException
import app.livecaster.media.gl.GpuTimer
import app.livecaster.media.gl.OutputRotation
import app.livecaster.media.gl.RenderTarget
import app.livecaster.media.input.FeedAudio
import app.livecaster.media.input.FeedInput
import app.livecaster.media.input.FrameRequest
import app.livecaster.media.input.MediaInputs
import app.livecaster.media.overlay.AlertTimeline
import app.livecaster.media.overlay.AnimatedTextures
import app.livecaster.media.overlay.Artwork
import app.livecaster.media.overlay.ArtworkPainter
import app.livecaster.media.overlay.ClockText
import app.livecaster.media.overlay.CommentFlow
import app.livecaster.media.overlay.DesignCanvas
import app.livecaster.media.overlay.OverlayPlanner
import app.livecaster.media.overlay.OverlayTextures
import app.livecaster.media.overlay.PinTimeline
import app.livecaster.media.overlay.ReactionStage
import app.livecaster.media.overlay.TextMotions
import app.livecaster.media.overlay.WebWidget
import app.livecaster.media.overlay.WidgetPage
import app.livecaster.media.overlay.WidgetTextures
import app.livecaster.media.playlist.PlaylistPlayer
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/** ウィジェットの作り方。試験で、通信しないページに差し替える。 */
internal typealias WidgetFactory = (Context, WidgetPage, Surface) -> WebWidget

/** 映像のうち、利用者と自動制御が変えられるもの。いつも最後の値だけを使う。 */
internal data class VideoSettings(
    val scene: Scene,
    val overlay: OverlayContent,
    val effects: EffectSettings,
    val controls: CameraControls,
    val quality: QualityState,
    val feeds: Map<FeedSource, FeedInput> = emptyMap(),
)

/**
 * カメラの絵 → 合成 → 符号化器とプレビュー。GL のスレッド1本で全部を行う。
 *
 * 描くきっかけはカメラのコマ。カメラが止まっている（切り替え中・取り上げられた・場面に無い）あいだは、
 * 同じ間隔のタイマーで最後の画を描き続け、配信の映像を途切れさせない。
 */
internal class VideoPipeline(
    private val context: Context,
    private val inputs: MediaInputs,
    private val assets: AssetResolver,
    private val clock: Clock,
    private val config: EngineConfig,
    private val hub: SinkHub,
    private val widgetFactory: WidgetFactory,
    private val listener: Listener,
    initial: VideoSettings,
) {
    interface Listener {
        fun onVideoProblem(place: String, failure: EngineFailure?)

        /** 続けられない。以後は何も描かない。 */
        fun onVideoFatal(failure: EngineFailure)

        fun onAlertSound(file: File, volume: Float)

        /** 動画と曲の貼り付けの音。流していなければ null。 */
        fun onPlaylistAudio(audio: FeedAudio?)

        /** 頼まれた画質では始められず、ふつうの画質に下げた。 */
        fun onVideoReduced()

        fun onInset(state: InsetState)
    }

    /** 符号化しているあいだだけある。 */
    private class Session(startNs: Long, val keyFrameIntervalSec: Int) {
        val gate = PtsGate(startNs)

        /** 1コマでも出てきたか。出たあとは、符号化の方式を変えない（受け手が受け取れない）。 */
        @Volatile
        var produced = false
    }

    private class OpenFeed(val input: FeedInput, val video: VideoSource) {
        /** 切れている。止まった絵を出し続けないよう、つながるまで描かない。 */
        var lost = false
        val drawable get() = video.takeIf { it.hasImage && !lost }
    }

    private class Preview(val surface: Surface, val window: EglCore.Window)

    /** 累計。1秒ごとの集計が、別のスレッドから読む。 */
    val captured = AtomicLong()
    val encoded = AtomicLong()
    val dropped = AtomicLong()
    val composeTime = RollingPercentile()

    private val glThread = HandlerThread("gl").apply { start() }
    private val glHandler = Handler(glThread.looper)
    private val encoderThread = HandlerThread("encoder").apply { start() }
    private val encoderHandler = Handler(encoderThread.looper)
    private val landscape = config.orientation == Orientation.LANDSCAPE
    private val design = DesignCanvas(landscape)

    // ここから下は GL のスレッドだけで触る。
    private var settings = initial

    /** 頼まれた画質の符号化器が使えないと分かった。準備し直すまで、ふつうの画質で続ける。 */
    private var reduced = false
    private var failed = false
    private lateinit var egl: EglCore
    private lateinit var gl: AndroidGl
    private lateinit var compositor: Compositor
    private lateinit var faces: FaceDesk
    private var facesFailed = false
    private lateinit var gpuTimer: GpuTimer
    private lateinit var overlays: OverlayTextures
    private lateinit var widgets: WidgetTextures
    private val clockText = ClockText()
    private val alerts = AlertTimeline()
    private val pins = PinTimeline()
    private val comments = CommentFlow()
    private val reactions = ReactionStage()
    private lateinit var animations: AnimatedTextures
    private val playlist = PlaylistStage(assets, ::openPlaylistVideo) { listener.onPlaylistAudio(it) }

    /** 合わせてほしい1点と、それがカメラの絵のどこだったか。絵が動いても、頼まれたときの場所のままにする。 */
    private var focused: Pair<FocusPoint, Pair<Float, Float>>? = null
    private var composed: RenderTarget? = null

    private var plan = CameraPlan(null, null)

    // カメラの一覧と記録を読むので、呼び出し側のスレッドでは作らない。
    private val inset by lazy { FrontInset(inputs.pairs, inputs.capabilities.frontAndBackTogether, hasPicture = { pictureOf(it) != null }) }
    private var insetPlan = InsetPlan()
    private val sources = HashMap<CameraFacing, VideoSource>()
    private var shown: VideoSource? = null

    /** カメラを放したあとも、最後のコマを出しているもの。後ろほど新しい。 */
    private val kept = ArrayList<VideoSource>()

    /** 前のカメラを、配信の大きさで開いてあるか。 */
    private var frontIsFull = false
    private val feeds = HashMap<FeedSource, OpenFeed>()
    private val pacer = FramePacer(initial.quality.fps)
    private var latencyNs = 0L
    private val firstImage = CompletableDeferred<EngineFailure?>()
    private val cameraStall = StallDetector(inputs.stallLimits.cameraMs)
    private val gpuReady = CompletableDeferred<EngineFailure?>()

    private var session: Session? = null

    /** 呼び出し側（キーフレームの頼み）も別のスレッドから読む。 */
    @Volatile
    private var encoder: VideoEncoder? = null
    private var encoderWindow: EglCore.Window? = null
    private var retiring: VideoEncoder? = null
    private var encoderFailures = 0
    private val afterRetired = ArrayList<() -> Unit>()

    private var preview: Preview? = null
    private var previewBlanked = false
    private val previewLimiter = RateLimiter()

    private var displayRotation: Int? = null
    private val displays = context.getSystemService(DisplayManager::class.java)
    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = Unit

        override fun onDisplayRemoved(displayId: Int) = Unit

        override fun onDisplayChanged(displayId: Int) {
            if (displayId == Display.DEFAULT_DISPLAY) guarded { readRotation() }
        }
    }
    private val insetTick = object : Runnable {
        override fun run() = guarded {
            if (plan.pip == null) return@guarded
            glHandler.postDelayed(this, FrontInset.TICK_MS)
            inset.tick(clock.monotonicMs())
            followInset()
        }
    }
    private val holdTick = Runnable { guarded { renderHeld() } }
    private val reopenEncoder = Runnable { guarded { openEncoder() } }
    private val firstFrameTimeout = Runnable { guarded { onNoFirstFrame() } }
    private val retireTimeout = Runnable { guarded { retiring?.let(::onRetired) } }

    init {
        // 上の全部の用意が済んでから、ほかのどの頼みよりも先に行う。
        glHandler.post {
            try {
                setUp()
                gpuReady.complete(null)
            } catch (e: RuntimeException) {
                Log.e(TAG, "GPU を用意できない", e)
                failed = true
                gpuReady.complete(EngineFailure.GPU)
            }
        }
    }

    // --- 外から呼ぶ口（どのスレッドからでも） ---

    /** GPU とカメラが開き、最初の画が届くか、開けない理由が分かるまで待つ。 */
    suspend fun awaitReady(): EngineFailure? {
        gpuReady.await()?.let { return it }
        return withTimeoutOrNull(FIRST_IMAGE_WAIT_MS) { firstImage.await() }
    }

    fun update(next: VideoSettings) = post { apply(next) }

    /** @return 符号化器を開けたか。 */
    suspend fun startEncoding(startNs: Long, keyFrameIntervalSec: Int): Boolean {
        val opened = CompletableDeferred<Boolean>()
        glHandler.post {
            guarded {
                session = Session(startNs, keyFrameIntervalSec)
                encoderFailures = 0
                opened.complete(openEncoder())
                syncSources()
                scheduleHold(0)
            }
            opened.complete(false)
        }
        return opened.await()
    }

    /** 残りを出し終えてから返る。 */
    suspend fun stopEncoding() {
        val done = CompletableDeferred<Unit>()
        glHandler.post {
            session = null
            glHandler.removeCallbacks(reopenEncoder)
            glHandler.removeCallbacks(firstFrameTimeout)
            guarded {
                retireEncoder { done.complete(Unit) }
                syncSources()
            }
            if (failed) done.complete(Unit)
        }
        awaitGl(done)
    }

    /** GPU か符号化器が固まっていると、GL のスレッドはもう戻らない。配信の終了まで道連れにしない。 */
    private suspend fun awaitGl(done: CompletableDeferred<Unit>) {
        if (withTimeoutOrNull(GL_WAIT_MS) { done.await() } == null) Log.e(TAG, "GL のスレッドが戻らない")
    }

    fun requestKeyFrame() {
        encoder?.requestKeyFrame()
    }

    fun refreshInset() = post {
        inset.refresh(clock.monotonicMs())
        followInset()
    }

    fun recheckInset() = post {
        inset.recheck(clock.monotonicMs())
        followInset()
    }

    fun attachPreview(surface: Surface, width: Int, height: Int) = post {
        dropPreview()
        if (width <= 0 || height <= 0 || !surface.isValid) return@post
        preview = try {
            Preview(surface, egl.createWindow(surface, width, height).apply { doNotWaitForDisplay() })
        } catch (e: GlException) {
            Log.w(TAG, "プレビューの面に描けない", e)
            null
        }
        previewBlanked = false
        scheduleHold(0)
    }

    fun detachPreview() {
        val done = CountDownLatch(1)
        val posted = glHandler.post {
            guarded { dropPreview() }
            done.countDown()
        }
        if (posted && !done.await(DETACH_WAIT_MS, TimeUnit.MILLISECONDS)) Log.e(TAG, "プレビューを外し終わらない")
    }

    suspend fun close() {
        val done = CompletableDeferred<Unit>()
        glHandler.post {
            tearDown()
            done.complete(Unit)
        }
        awaitGl(done)
        glThread.quitSafely()
        encoderThread.quitSafely()
    }

    // --- GL のスレッド ---

    private fun post(block: () -> Unit) {
        glHandler.post { guarded(block) }
    }

    private inline fun guarded(block: () -> Unit) {
        if (failed) return
        try {
            block()
        } catch (e: RuntimeException) {
            // GPU の失敗のほか、機種ごとの OS の側が約束に無い例外を投げることがある。
            // このスレッドで落とすとアプリごと終わるので、作り直しに回す。
            Log.e(TAG, "映像の失敗", e)
            fatal(EngineFailure.GPU)
        }
    }

    private fun fatal(failure: EngineFailure) {
        failed = true
        glHandler.removeCallbacks(insetTick)
        glHandler.removeCallbacks(holdTick)
        glHandler.removeCallbacks(reopenEncoder)
        glHandler.removeCallbacks(firstFrameTimeout)
        // stopEncoding・open で待っている人を、待たせたままにしない。
        afterRetired.toList().also { afterRetired.clear() }.forEach { it() }
        firstImage.complete(failure)
        listener.onVideoFatal(failure)
    }

    private fun setUp() {
        egl = EglCore()
        gl = AndroidGl()
        compositor = Compositor(gl)
        faces = FaceDesk(gl, compositor)
        gpuTimer = GpuTimer()
        animations = AnimatedTextures(gl, assets, ::post)
        overlays = OverlayTextures(gl, ArtworkPainter(assets, design.shortSide), ::post)
        widgets = WidgetTextures(gl, glHandler) { page, surface -> widgetFactory(context, page, surface) }
        readRotation()
        displays.registerDisplayListener(displayListener, glHandler)
        val first = settings
        syncSources()
        syncWidgets()
        noteAlert(first)
        if (plan.main == null) firstImage.complete(null)
    }

    private fun tearDown() {
        failed = true
        glHandler.removeCallbacksAndMessages(null)
        if (!::egl.isInitialized) return
        displays.unregisterDisplayListener(displayListener)
        closing { encoderWindow?.close() }
        encoderWindow = null
        closing { encoder?.release() }
        encoder = null
        closing { retiring?.release() }
        retiring = null
        (sources.values + kept + listOfNotNull(shown)).toSet().forEach { closing { it.dispose() } }
        sources.clear()
        kept.clear()
        shown = null
        feeds.values.forEach { closing { it.video.dispose() } }
        feeds.clear()
        closing { playlist.close() }
        if (::widgets.isInitialized) {
            closing { widgets.close() }
            closing { overlays.close() }
            closing { animations.close() }
            closing { gpuTimer.close() }
            closing { faces.close() }
            closing { compositor.close() }
        }
        composed?.let { closing { gl.deleteTarget(it) } }
        composed = null
        closing { preview?.window?.close() }
        preview = null
        closing { egl.close() }
    }

    /** GPU が失われたあとの片づけでも、残りを続ける。途中でやめると、カメラと符号化器を握ったままになり、次が開けない。 */
    private inline fun closing(step: () -> Unit) {
        try {
            step()
        } catch (e: RuntimeException) {
            Log.w(TAG, "片づけの途中", e)
        }
    }

    private fun apply(next: VideoSettings) {
        val before = settings
        if (next == before) return
        settings = next
        if (next.scene != before.scene) syncWidgets()
        syncSources()
        noteAlert(next)
        if (next.quality.resolution != before.quality.resolution && session != null) {
            // 大きさは途中で変えられない。前の符号化器が残りを出し終えてから、新しいものに替える（順番を守るため）。
            glHandler.removeCallbacks(reopenEncoder)
            retireEncoder { openEncoder() }
        } else {
            encoder?.setBitrate(next.quality.videoBitrateKbps)
        }
        if (next.quality.preview != PreviewMode.OFF) previewBlanked = false
        if (isWatched()) scheduleHold(pacer.intervalNs)
    }

    /** いま使う画質。 */
    private val quality: QualityState
        get() = settings.quality.let {
            if (reduced) it.copy(resolution = minOf(it.resolution, Resolution.P1080), fps = minOf(it.fps, BASIC_FPS)) else it
        }

    private fun allows(load: OptionalLoad) = settings.quality.thermalLevel.allows(load)

    private fun noteAlert(now: VideoSettings) {
        pins.update(now.overlay.pinnedComment, clock.monotonicMs())
        reactions.update(now.overlay.reaction, allows(OptionalLoad.MOTION), clock.monotonicMs())
        val event = now.overlay.alert
        if (!alerts.update(event, clock.monotonicMs())) return
        val layer = OverlayPlanner.alertLayer(now.scene, event) ?: return
        val sound = layer.soundAssetId?.let(assets::resolve) ?: return
        listener.onAlertSound(sound, layer.soundVolume)
    }

    // --- カメラ ---

    private fun syncSources() {
        val capabilities = inputs.capabilities
        plan = CameraPlan.of(settings.scene, capabilities.cameras.map { it.facing }.toSet())
        val zoomsOut = settings.controls.zoom < 1f && capabilities.cameras.any { it.facing == plan.main && it.minZoom < 1f }
        inset.update(InsetWish(plan.pip, zoomsOut, settings.quality.thermalLevel, live = session != null), clock.monotonicMs())
        insetPlan = inset.plan
        listener.onInset(insetPlan.state)
        glHandler.removeCallbacks(insetTick)
        if (plan.pip != null) glHandler.postDelayed(insetTick, FrontInset.TICK_MS)
        pacer.fps = paceFps

        val open = setOfNotNull(plan.main.takeIf { insetPlan.openMain }, plan.pip.takeIf { insetPlan.openPip })
        val isPair = open.size > 1
        val request = FrameRequest(
            shortSide = quality.resolution.shortSide,
            fps = pacer.fps,
            controls = settings.controls,
            concurrent = isPair && !insetPlan.joins,
            focusAt = focusAt(),
        )
        // 倍率・ピント・明るさ・ライトは、主の画面を見て決めたもの。小窓のカメラには効かせない。
        val beside = request.copy(
            fps = insetPlan.pipFps,
            controls = CameraControls(stabilization = settings.controls.stabilization),
            focusAt = null,
        )
        // 先に閉じる。同時に開けない端末では、放さないと次が開かない。
        for (facing in CameraFacing.entries) {
            if (facing in open) continue
            if (facing == CameraFacing.FRONT) frontIsFull = false
            val source = sources.remove(facing) ?: continue
            source.stop()
            listener.onVideoProblem(place(facing), null)
            kept += source
        }
        for (facing in open) {
            val current = sources[facing]
            val mine = (if (facing == plan.main) request else beside).copy(shortSide = shortSideOf(facing, isPair))
            if (current != null) {
                current.update(mine)
            } else {
                sources[facing] = VideoSource(
                    facing,
                    gl,
                    glHandler,
                    encoderHandler,
                    inputs.createVideo(facing),
                    onGl = ::post,
                    onFrame = { source, at, skipped -> guarded { onSourceFrame(source, at, skipped) } },
                    onProblem = { source, failure -> onSourceProblem(source, failure) },
                ).also { it.open(mine) }
            }
        }
        val main = plan.main
        if (main == null) {
            show(null)
        } else {
            // 入れ替えたときは、小窓に出ていた絵をすぐ大きくする。写真だったなら、そのカメラが開くまで写真を出す。
            pictureOf(main)?.let(::show)
        }
        sweep()
        syncFeeds()
        syncPlaylist()
    }

    /**
     * カメラに頼む絵の短辺。2台のときは、前のカメラを小さくして熱を抑える。
     * 開いているカメラの大きさを変えると絵が一瞬止まるので、入れ替えても変えない。
     */
    private fun shortSideOf(facing: CameraFacing, isPair: Boolean): Int {
        val full = quality.resolution.shortSide
        if (facing == CameraFacing.BACK) return if (isPair) minOf(full, PAIR_BACK_SIDE) else full
        if (!isPair) frontIsFull = true
        return if (frontIsFull) minOf(full, if (isPair) PAIR_BACK_SIDE else full) else minOf(full, PAIR_FRONT_SIDE)
    }

    /** 2台のときは、カメラが続けて出せるコマ数に合わせる。届くより多く描くと、同じ絵が不規則に混じって、がたついて見える。 */
    private val paceFps get() = minOf(quality.fps, insetPlan.mainFps ?: quality.fps)

    /** [inset] の答えが変わっていたら、カメラを開き直す。 */
    private fun followInset() {
        val restarts = inset.takeRestartMain()
        if (inset.plan != insetPlan) syncSources()
        // 小窓を閉じたあとに行う。
        if (restarts) plan.main?.let { sources[it] }?.restart()
    }

    /** このカメラのいちばん新しい絵。閉じていれば最後のコマ。 */
    private fun pictureOf(facing: CameraFacing): VideoSource? =
        sources[facing]?.takeIf { it.hasImage } ?: kept.lastOrNull { it.facing == facing && it.hasImage }

    /** 閉じたカメラのうち、もう画面に出ないものを捨てる。 */
    private fun sweep() {
        val inUse = setOfNotNull(shown, plan.pip?.let(::pictureOf))
        kept.removeAll { source -> (source !in inUse).also { if (it) source.dispose() } }
    }

    /** 触った1点が、カメラの絵のどこか。まだ絵が無ければ null。 */
    private fun focusAt(): Pair<Float, Float>? {
        val point = settings.controls.focus
        if (point == null) {
            focused = null
            return null
        }
        focused?.takeIf { it.first == point }?.let { return it.second }
        val source = shown?.takeIf { it.facing == plan.main } ?: return null
        val shape = source.shape ?: return null
        val layer = settings.scene.layers.firstOrNull { it is Layer.Camera } as Layer.Camera? ?: return null
        val at = Geometry.sourcePoint(
            shape.copy(mirrored = shape.mirrored != layer.mirrored),
            displayRotation ?: 0,
            layer.frame,
            design.width,
            design.height,
            point.x,
            point.y,
        )
        focused = point to at
        return at
    }

    private fun syncPlaylist() = playlist.sync(
        settings.scene.layers.firstOrNull { it is Layer.Playlist && it.visible && it.opacity > 0f } as Layer.Playlist?,
        paused = !allows(OptionalLoad.PLAYLIST),
        FrameRequest(quality.resolution.shortSide, quality.fps, CameraControls()),
    )

    private fun openPlaylistVideo(player: PlaylistPlayer, onFrame: () -> Unit) = VideoSource(
        facing = null,
        gl,
        glHandler,
        encoderHandler,
        player,
        onGl = ::post,
        onFrame = { _, _, _ -> onFrame() },
        onProblem = { _, _ -> },
    )

    /** 場面に出ている外の映像だけを開く。出していないあいだの復号・取り込みの熱を 0 にするため。 */
    private fun syncFeeds() {
        val wanted = settings.scene.layers.mapNotNull { layer ->
            (layer as? Layer.Feed)?.takeIf { it.visible && it.opacity > 0f }?.source
        }.mapNotNull { source -> settings.feeds[source]?.let { source to it } }.toMap()
        for ((source, open) in feeds.entries.toList()) {
            if (wanted[source] === open.input) continue
            feeds.remove(source)
            open.video.dispose()
            listener.onVideoProblem(place(source), null)
        }
        val request = FrameRequest(quality.resolution.shortSide, quality.fps, settings.controls)
        for ((source, input) in wanted) {
            val open = feeds[source]
            if (open != null) {
                open.video.update(request)
                continue
            }
            val video = VideoSource(
                facing = null,
                gl,
                glHandler,
                encoderHandler,
                input.createVideo(),
                onGl = ::post,
                // 描くきっかけは、いつもカメラのコマかタイマー。届いた絵は、次に描くときに使う。
                onFrame = { _, _, _ -> },
                onProblem = { video, failure ->
                    feeds[source]?.takeIf { it.video === video }?.let {
                        it.lost = failure != null
                        listener.onVideoProblem(place(source), if (it.lost) EngineFailure.FEED else null)
                    }
                },
            )
            feeds[source] = OpenFeed(input, video)
            video.open(request)
        }
    }

    /** 主の画面に出す絵を替える。前のものは、もう使わなければ片づける。 */
    private fun show(source: VideoSource?) {
        if (shown === source) return
        shown = source
        sweep()
    }

    private fun onSourceFrame(source: VideoSource, timestampNs: Long, skipped: Int) {
        val facing = source.facing
        if (facing == plan.main) onMainFrame(source, timestampNs, skipped)
        if (facing == null || plan.pip == null) return
        if (facing == plan.pip && kept.isNotEmpty()) sweep()
        inset.onFrame(facing, timestampNs, skipped, clock.monotonicMs())
        followInset()
    }

    private fun onMainFrame(source: VideoSource, timestampNs: Long, skipped: Int) {
        captured.addAndGet(1L + skipped)
        dropped.addAndGet(skipped.toLong())
        latencyNs = source.latencyNs
        show(source)
        firstImage.complete(null)
        if (isWatched() && pacer.accept(timestampNs)) render(timestampNs)
    }

    private fun onSourceProblem(source: VideoSource, failure: EngineFailure?) {
        val facing = source.facing ?: return
        if (sources[facing] !== source) return
        val triedPair = insetPlan.isPair
        if (failure != null && plan.pip != null) {
            inset.onLost(facing, clock.monotonicMs())
            followInset()
        }
        // 小窓のカメラの失敗は、写真に替わるだけ。
        if (facing != plan.main || sources[facing] !== source) return
        listener.onVideoProblem(place(facing), failure)
        // 使われているだけなら、空いたら自分で開くので、準備は済んだものとして進める。
        // 2台を開こうとしての失敗なら、1台で開き直すのを待つ。
        if (failure != null && !triedPair) firstImage.complete(failure.takeIf { it != EngineFailure.CAMERA_BUSY })
    }

    private fun place(facing: CameraFacing) = "camera-$facing"

    private fun place(source: FeedSource) = "feed-$source"

    private fun readRotation() {
        if (!inputs.followsDeviceRotation) {
            displayRotation = 0
            return
        }
        val display = displays.getDisplay(Display.DEFAULT_DISPLAY) ?: return
        val degrees = when (display.rotation) {
            Surface.ROTATION_90 -> 90
            Surface.ROTATION_180 -> 180
            Surface.ROTATION_270 -> 270
            else -> 0
        }
        // この大きさは、端末を自然な向きに持ったときのもの（タブレットは横が自然な向き）。
        val naturalLandscape = display.mode.physicalWidth > display.mode.physicalHeight
        displayRotation = OutputRotation.resolve(landscape, naturalLandscape, degrees, displayRotation)
    }

    // --- 描く ---

    private fun isWatched() = session != null || preview != null

    private fun renderHeld() {
        if (!isWatched()) return
        reviveCamera()
        render(SystemClock.elapsedRealtimeNanos() - latencyNs, held = true)
    }

    /** 失敗の知らせも無いまま絵が来なくなることがある。待っていても戻らないので、開き直す。 */
    private fun reviveCamera() {
        val source = plan.main?.let { sources[it] } ?: return cameraStall.reset()
        if (!cameraStall.isStalled(captured.get(), clock.monotonicMs())) return
        Log.w(TAG, "カメラの絵が来ない")
        cameraStall.reset()
        source.restart()
    }

    /** カメラのコマが来なければ、[afterNs] 後に最後の画を描く。 */
    private fun scheduleHold(afterNs: Long) {
        glHandler.removeCallbacks(holdTick)
        glHandler.postDelayed(holdTick, afterNs / 1_000_000)
    }

    private fun render(timestampNs: Long, held: Boolean = false) {
        val startedNs = System.nanoTime()
        val target = encoderWindow
        val ptsUs = session?.let {
            if (target == null) {
                // 符号化器の作り直しの途中。
                dropped.incrementAndGet()
                null
            } else {
                it.gate.next(timestampNs, minGapNs = pacer.intervalNs / 2)
            }
        }
        val screen = preview?.takeIf { wantsPreview(startedNs) }
        if (ptsUs != null || screen != null) {
            compose(if (ptsUs != null) target else null, ptsUs ?: 0, screen)
            if (!gpuTimer.isSupported) composeTime.add((System.nanoTime() - startedNs) / 1_000_000f)
        }
        val spentNs = System.nanoTime() - startedNs
        val interval = pacer.intervalNs
        scheduleHold(if (held || plan.main == null) (interval - spentNs).coerceAtLeast(0) else interval * 5 / 2)
    }

    private fun wantsPreview(nowNs: Long): Boolean = when (settings.quality.preview) {
        PreviewMode.FULL -> true
        PreviewMode.REDUCED -> previewLimiter.tryAcquire(nowNs, REDUCED_PREVIEW_FPS)
        PreviewMode.OFF -> {
            blankPreview()
            false
        }
    }

    private fun compose(target: EglCore.Window?, ptsUs: Long, screen: Preview?) {
        val resolution = quality.resolution
        val width = target?.width ?: if (landscape) resolution.longSide else resolution.shortSide
        val height = target?.height ?: if (landscape) resolution.shortSide else resolution.longSide
        val items = buildItems()
        if (faces.failed != facesFailed) {
            facesFailed = faces.failed
            listener.onVideoProblem(PLACE_FACE, EngineFailure.FACE.takeIf { facesFailed })
        }
        val color = ColorStage(ColorAdjust.of(settings.effects), settings.effects.filter)
        if (screen == null) {
            // 見る人のいないコマは、符号化器の面へ直接描く。写しが要らないぶん軽い。
            checkNotNull(target).makeCurrent()
            measured { compositor.draw(items, color, null, width, height) }
        } else {
            val shared = sharedTarget(width, height)
            if (target != null) target.makeCurrent() else egl.makeOffscreenCurrent()
            measured { compositor.draw(items, color, shared, width, height) }
            if (target != null) compositor.blit(shared, width, height)
        }
        if (target != null) submit(target, ptsUs)
        if (screen != null) drawPreview(screen)
    }

    private fun measured(draw: () -> Unit) = gpuTimer.measure(composeTime::add, draw)

    private fun submit(target: EglCore.Window, ptsUs: Long) {
        try {
            target.setTimestamp(ptsUs * 1_000)
            target.swap()
        } catch (e: GlException) {
            Log.e(TAG, "符号化器の面に渡せない", e)
            encoder?.let(::onEncoderError)
        }
    }

    private fun drawPreview(screen: Preview) {
        try {
            screen.window.makeCurrent()
            compositor.blit(checkNotNull(composed), screen.window.width, screen.window.height)
            screen.window.swap()
        } catch (e: GlException) {
            // 画面が先に消えた。配信は続ける。
            Log.w(TAG, "プレビューに描けない", e)
            dropPreview()
        }
    }

    /** 止めた絵が残ると、固まったように見える。1度だけ黒で塗る。 */
    private fun blankPreview() {
        val screen = preview ?: return
        if (previewBlanked) return
        previewBlanked = true
        try {
            screen.window.makeCurrent()
            gl.bindTarget(null, screen.window.width, screen.window.height)
            gl.clear()
            screen.window.swap()
        } catch (e: GlException) {
            Log.w(TAG, "プレビューを消せない", e)
            dropPreview()
        }
    }

    private fun dropPreview() {
        preview?.window?.close()
        preview = null
        composed?.let(gl::deleteTarget)
        composed = null
    }

    private fun sharedTarget(width: Int, height: Int): RenderTarget {
        composed?.let {
            if (it.width == width && it.height == height) return it
            gl.deleteTarget(it)
        }
        return gl.createTarget(width, height).also { composed = it }
    }

    private fun buildItems(): List<DrawItem> {
        val nowMs = clock.monotonicMs()
        val pip = plan.pip?.let(::pictureOf)
        val corrected = FaceDesk.corrected(shown, pip) { it.facing }
        val look = faces.plan(settings.effects, quality, nowMs)

        val moving = allows(OptionalLoad.MOTION)
        val drawnOverlays = HashSet<String>()
        val animated = HashSet<String>()
        val items = ArrayList<DrawItem>()
        for (layer in settings.scene.layers) {
            if (!layer.visible || layer.opacity <= 0f) continue
            when (layer) {
                is Layer.Camera -> shown?.let { items += camera(it, layer, 0f, layer.mirrored, look.takeIf { _ -> corrected === it }) }
                is Layer.CameraPip ->
                    pip?.let { items += camera(it, layer, layer.cornerRadius, layer.mirrored, look.takeIf { _ -> corrected === it }) }
                is Layer.Feed -> feeds[layer.source]?.drawable?.let { items += feed(it, layer) }
                is Layer.Widget -> widgets[layer]?.let { entry ->
                    entry.update(System.nanoTime(), minOf(layer.maxFps, quality.widgetFps))
                    if (entry.hasImage) {
                        items += DrawItem.Picture(entry.texture, true, entry.matrix, layer.frame, layer.opacity)
                    }
                }
                is Layer.Playlist -> {
                    drawnOverlays += layer.id
                    playlist.item(layer, design, overlays)?.let { items += it }
                }
                is Layer.Image -> {
                    val frame = if (moving && config.animatedImages) {
                        animated += layer.id
                        animations.request(layer.id, layer.assetId, nowMs)
                    } else {
                        null
                    }
                    if (frame != null) items += picture(frame, layer) else overlay(layer, nowMs, moving, drawnOverlays)?.let { items += it }
                }
                else -> overlay(layer, nowMs, moving, drawnOverlays)?.let { items += it }
            }
        }
        addReactions(items, nowMs, drawnOverlays)
        overlays.retain(drawnOverlays)
        animations.retain(animated)
        return items
    }

    private fun camera(source: VideoSource, layer: Layer, radius: Float, mirrored: Boolean, look: FaceLook?): DrawItem.Camera {
        val plain = DrawItem.Camera(
            texture = source.texture,
            surfaceMatrix = source.matrix,
            source = checkNotNull(source.shape).let { it.copy(mirrored = it.mirrored != mirrored) },
            deviceRotation = displayRotation ?: 0,
            frame = layer.frame,
            opacity = layer.opacity,
            cornerRadius = radius,
        )
        return if (look == null) plain else faces.put(plain, look, System.nanoTime())
    }

    private fun feed(source: VideoSource, layer: Layer.Feed): DrawItem {
        val shape = checkNotNull(source.shape)
        val frame = if (layer.fill) {
            layer.frame
        } else {
            ContentRect.fittedFrame(shape.width, shape.height, layer.frame, design.width, design.height)
        }
        return DrawItem.Camera(source.texture, source.matrix, shape, displayRotation ?: 0, frame, layer.opacity, layer.cornerRadius)
    }

    private fun overlay(layer: Layer, nowMs: Long, moving: Boolean, drawn: MutableSet<String>): DrawItem? {
        if (layer is Layer.PinnedComment && !pins.isShown(layer.hideAfterMs, nowMs)) return null
        val content = if (layer is Layer.Comments) {
            settings.overlay.copy(comments = comments.visible(settings.overlay.comments, layer.maxCount, layer.hideAfterMs, nowMs))
        } else {
            settings.overlay
        }
        val artwork = OverlayPlanner.artwork(
            layer,
            content,
            { clockText.format(it, clock.epochMs()) },
            design,
            moving,
        ) ?: return null
        val look = if (layer is Layer.Alert) alerts.look(layer.durationMs, nowMs) ?: return null else null
        drawn += layer.id
        // 消したコメントや、別の人の通知を、一瞬でも出さない。流れるコメントは、替わるたびに瞬くよりも前の絵のままにする。
        val fresh = layer is Layer.Alert || layer is Layer.PinnedComment
        val ready = overlays.request(layer.id, artwork, allowStale = !fresh) ?: return null
        if (layer is Layer.Text && moving && layer.motion != TextMotion.NONE) return movingText(ready, layer, nowMs)
        return picture(ready, layer, look?.opacity ?: 1f, look?.scale ?: 1f)
    }

    private fun picture(ready: OverlayTextures.Ready, layer: Layer, opacity: Float = 1f, scale: Float = 1f) = DrawItem.Picture(
        texture = ready.texture,
        external = false,
        textureMatrix = Geometry.FLIP_Y,
        frame = layer.frame,
        opacity = layer.opacity * opacity,
        content = contentOf(ready, layer.frame),
        scale = scale,
    )

    private fun contentOf(ready: OverlayTextures.Ready, frame: Frame) =
        ready.content ?: ContentRect.fitInside(ready.width, ready.height, frame, design.width, design.height)

    private fun movingText(ready: OverlayTextures.Ready, layer: Layer.Text, nowMs: Long): DrawItem? {
        val speed = SCROLL_PER_SEC / layer.frame.width
        val look = TextMotions.look(layer.motion, layer.frame, contentOf(ready, layer.frame), speed, nowMs) ?: return null
        return DrawItem.Picture(
            ready.texture,
            external = false,
            look.textureMatrix,
            look.frame,
            layer.opacity * look.opacity,
            look.content,
        )
    }

    /** 感情の効果。いつもいちばん手前。 */
    private fun addReactions(items: MutableList<DrawItem>, nowMs: Long, drawn: MutableSet<String>) {
        for ((kind, particles) in reactions.look(nowMs)) {
            val key = "reaction-$kind"
            drawn += key
            val ready = overlays.request(key, Artwork.Emoji(ReactionStage.emoji(kind)), allowStale = true) ?: continue
            for (p in particles) {
                val w = p.size * design.shortSide / design.width
                val h = p.size * design.shortSide / design.height
                val frame = Frame(p.x - w / 2, p.y - h / 2, w, h, p.rotationDeg)
                items += DrawItem.Picture(ready.texture, external = false, Geometry.FLIP_Y, frame, p.opacity)
            }
        }
    }

    private fun syncWidgets() =
        widgets.sync(settings.scene.layers.filterIsInstance<Layer.Widget>().filter { it.visible && it.opacity > 0f })

    // --- 符号化器 ---

    private fun openEncoder(): Boolean {
        val current = session ?: return false
        if (encoder != null || retiring != null) return true
        val quality = quality
        val spec = VideoSpec(
            width = if (landscape) quality.resolution.longSide else quality.resolution.shortSide,
            height = if (landscape) quality.resolution.shortSide else quality.resolution.longSide,
            fps = pacer.fps,
            bitrateKbps = quality.videoBitrateKbps,
            keyFrameIntervalSec = current.keyFrameIntervalSec,
            codec = if (reduced) VideoCodec.H264 else config.codec,
        )
        return try {
            val opened = VideoEncoder(spec, encoderHandler, EncoderListener(current))
            encoder = opened
            encoderWindow = egl.createWindow(opened.surface, spec.width, spec.height)
            glHandler.removeCallbacks(firstFrameTimeout)
            if (canReduce()) glHandler.postDelayed(firstFrameTimeout, FIRST_FRAME_WAIT_MS)
            true
        } catch (e: IOException) {
            Log.e(TAG, "符号化器を開けない", e)
            if (reduce()) return openEncoder()
            encoderFailed()
            false
        } catch (e: GlException) {
            Log.e(TAG, "符号化器の面を作れない", e)
            encoder?.release()
            encoder = null
            if (reduce()) return openEncoder()
            encoderFailed()
            false
        }
    }

    /** まだ1コマも出していなければ、ふつうの画質に下げて始め直せる（F-27）。 */
    private fun canReduce(): Boolean {
        if (reduced || session?.produced != false) return false
        val wanted = settings.quality
        return config.codec != VideoCodec.H264 || wanted.resolution > Resolution.P1080 || wanted.fps > BASIC_FPS
    }

    private fun reduce(): Boolean {
        if (!canReduce()) return false
        Log.w(TAG, "頼まれた画質で始められないので、ふつうの画質に下げる")
        reduced = true
        syncSources()
        listener.onVideoReduced()
        return true
    }

    /** 開けたのに、いつまでも1コマも出てこない。 */
    private fun onNoFirstFrame() {
        val stuck = encoder ?: return
        if (canReduce()) onEncoderError(stuck)
    }

    /** いまの符号化器に残りを出させてから片づけ、[then] を行う。無ければすぐ行う。 */
    private fun retireEncoder(then: () -> Unit) {
        afterRetired += then
        encoderWindow?.close()
        encoderWindow = null
        val old = encoder
        if (old != null) {
            encoder = null
            retiring = old
            old.finish()
            glHandler.postDelayed(retireTimeout, RETIRE_WAIT_MS)
        } else if (retiring == null) {
            runAfterRetired()
        }
    }

    private fun onRetired(old: VideoEncoder) {
        if (retiring !== old) return
        glHandler.removeCallbacks(retireTimeout)
        old.release()
        retiring = null
        runAfterRetired()
    }

    private fun runAfterRetired() {
        val waiting = afterRetired.toList()
        afterRetired.clear()
        waiting.forEach { it() }
    }

    private fun onEncoderError(broken: VideoEncoder) {
        if (broken === retiring) {
            onRetired(broken)
            return
        }
        if (broken !== encoder) return
        encoderWindow?.close()
        encoderWindow = null
        broken.release()
        encoder = null
        if (reduce()) openEncoder() else encoderFailed()
    }

    private fun encoderFailed() {
        encoderFailures++
        if (encoderFailures > MAX_ENCODER_FAILURES) {
            fatal(EngineFailure.ENCODER)
            return
        }
        listener.onVideoProblem(PLACE_ENCODER, EngineFailure.ENCODER)
        glHandler.removeCallbacks(reopenEncoder)
        glHandler.postDelayed(reopenEncoder, encoderFailures * 200L)
    }

    /** 符号化のスレッドで動く。GL のスレッドのものに触るときは [post] する。 */
    private inner class EncoderListener(private val current: Session) : VideoEncoder.Listener {
        private val keys = KeyFrameSchedule(current.keyFrameIntervalSec)
        private var healthy = false

        override fun onFormat(encoder: VideoEncoder, format: VideoFormat) = hub.onVideoFormat(format)

        override fun onFrame(encoder: VideoEncoder, frame: EncodedFrame) {
            encoded.incrementAndGet()
            keys.onEncoded(frame.ptsUs, frame.isKeyFrame)
            if (keys.shouldRequest(frame.ptsUs)) encoder.requestKeyFrame()
            hub.onFrame(frame)
            if (!healthy) {
                healthy = true
                current.produced = true
                listener.onVideoProblem(PLACE_ENCODER, null)
                post { encoderFailures = 0 }
            }
        }

        override fun onFinished(encoder: VideoEncoder) = post { onRetired(encoder) }

        override fun onError(encoder: VideoEncoder) = post { onEncoderError(encoder) }
    }

    private companion object {
        const val TAG = "VideoPipeline"
        const val PLACE_ENCODER = "video-encoder"
        const val PLACE_FACE = "face"
        const val FIRST_IMAGE_WAIT_MS = 5_000L
        const val RETIRE_WAIT_MS = 500L

        /** [RETIRE_WAIT_MS] と、カメラを放す長さより長く。 */
        const val GL_WAIT_MS = 5_000L
        const val DETACH_WAIT_MS = 2_000L
        const val REDUCED_PREVIEW_FPS = 10
        const val MAX_ENCODER_FAILURES = 5
        const val BASIC_FPS = 30

        /** 前後同時のカメラの大きさ。Galaxy A56 で15秒続けて確かめた組。 */
        const val PAIR_BACK_SIDE = 1080
        const val PAIR_FRONT_SIDE = 720

        /** ふつうは1秒以内に出てくる。 */
        const val FIRST_FRAME_WAIT_MS = 3_000L

        /** 流す文字の速さ。1秒に、画面の幅のどれだけ動くか。 */
        const val SCROLL_PER_SEC = 0.18f
    }
}
