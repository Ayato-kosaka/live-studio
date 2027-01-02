package app.livecaster.live

import android.os.Build
import android.util.Log
import androidx.core.net.toUri
import androidx.datastore.core.DataStore
import app.livecaster.BuildConfig
import app.livecaster.core.chat.ChatConnection
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.chat.ChatHub
import app.livecaster.core.chat.EarlierSupport
import app.livecaster.core.chat.QuotaPacer
import app.livecaster.core.chat.SpamSuspect
import app.livecaster.core.control.ControlInput
import app.livecaster.core.control.NetworkInput
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.QualityController
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalInput
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.metrics.InsightsRecorder
import app.livecaster.core.metrics.MarkKind
import app.livecaster.core.metrics.MetricSample
import app.livecaster.core.metrics.SessionHeader
import app.livecaster.core.metrics.SessionInsights
import app.livecaster.core.profile.NetworkKind
import app.livecaster.core.profile.OutcomeRecorder
import app.livecaster.core.profile.StartContext
import app.livecaster.core.profile.StartSuggestion
import app.livecaster.core.remote.Feature
import app.livecaster.core.remote.featuresInUse
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.OverlayContent
import app.livecaster.core.scene.Reaction
import app.livecaster.core.scene.ReactionKind
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.Stroke
import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.BroadcastStatus
import app.livecaster.core.youtube.IngestStatus
import app.livecaster.core.youtube.LiveApi
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.NewBroadcast
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.PublicLive
import app.livecaster.core.youtube.StatisticsApi
import app.livecaster.data.HistoryStore
import app.livecaster.data.SessionStart
import app.livecaster.device.DeviceMonitor
import app.livecaster.media.BgmSettings
import app.livecaster.media.CameraCapabilities
import app.livecaster.media.CameraControls
import app.livecaster.media.EngineConfig
import app.livecaster.media.EngineFailure
import app.livecaster.media.EngineState
import app.livecaster.media.FocusPoint
import app.livecaster.media.MicDevice
import app.livecaster.media.RecordingConfig
import app.livecaster.media.RecordingState
import app.livecaster.media.WhiteBalance
import app.livecaster.remote.RemoteConfig
import app.livecaster.scene.SceneRepository
import app.livecaster.scene.activeFor
import app.livecaster.scene.camera
import app.livecaster.scene.changePip
import app.livecaster.scene.flippedCamera
import app.livecaster.scene.withScene
import app.livecaster.store.AppSettings
import app.livecaster.store.Destination
import app.livecaster.store.OpenSession
import app.livecaster.store.Recap
import app.livecaster.store.SoundSettings
import app.livecaster.store.StreamKeyStore
import app.livecaster.store.save
import app.livecaster.stream.DelayedPublisher
import app.livecaster.stream.PublishFailure
import app.livecaster.stream.PublishState
import app.livecaster.stream.PublishTarget
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.distinctUntilChangedBy
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.transformLatest
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** 前面サービスの出し入れ。 */
interface ForegroundHost {
    /** 画面が前にあるときだけ呼ぶ。OS に断られたら false。 */
    suspend fun enter(): Boolean

    suspend fun leave()

    /** 端末の画面を写す（F-20）前に、利用者の許可のあとで呼ぶ。配信中だけ。OS に断られたら false。 */
    suspend fun allowScreen(): Boolean
}

/**
 * 配信の組み立てと進行。部品（映像・送信・コメント・自動制御・記録）をつなぎ、画面と通知に [status] を見せる。
 *
 * プロセスに1つ。画面が消えても・回転しても続き、配信中は [ForegroundHost] がプロセスを前面に保つ。
 * [scope] は1つのスレッドで順に動くものを渡す（中の値を鍵なしで持つため）。
 */
class LiveController(
    private val parts: LiveParts,
    private val device: DeviceMonitor,
    private val settingsStore: DataStore<AppSettings>,
    private val scenes: SceneRepository,
    private val keys: StreamKeyStore,
    private val history: HistoryStore,
    private val broadcasts: MadeBroadcasts,
    private val fetchedRemote: StateFlow<RemoteConfig>,
    private val foreground: ForegroundHost,
    private val recordingDirectory: File,
    private val scope: CoroutineScope,
) {
    private val engine = parts.engine
    private val settings: Flow<AppSettings> = settingsStore.data
    private val current = MutableStateFlow(LiveStatus())
    val status: StateFlow<LiveStatus> = current.asStateFlow()

    /** 準備の画面を開いているか、配信しているか。作り直しで一瞬やめるだけなら、使い続けているとみなす。 */
    @OptIn(ExperimentalCoroutinesApi::class)
    val inUse: Flow<Boolean> = current.map { it.isOnAir || it.engine != EngineState.Idle }.distinctUntilChanged().transformLatest {
        if (!it) delay(LINGER_MS)
        emit(it)
    }.distinctUntilChanged()

    private val fixedRemote = MutableStateFlow(fetchedRemote.value)

    /** 遠隔設定。配信の途中で画質や機能が勝手に変わらないように、配信中は始めたときのまま変えない。 */
    val remote: StateFlow<RemoteConfig> = fixedRemote.asStateFlow()

    private val suggested = MutableStateFlow<StartSuggestion?>(null)

    /** 下の init が別のスレッドで集め始めるので、それより前に作る。 */
    private val caption = MutableStateFlow<String?>(null)

    /** 次の配信の初期値。画面は、利用者の設定から変えた理由だけを短く知らせる。 */
    val suggestion: StateFlow<StartSuggestion?> = suggested.asStateFlow()

    /** 準備・開始・終了を1つずつ行う。 */
    private val transition = Mutex()
    private var startJob: Job? = null
    private var session: Session? = null
    private var preparedFor: EngineConfig? = null

    /** この開始で作った枠。始まるまでにやめたら消す。 */
    private var madeBroadcastId: String? = null
    private var ignoreSuggestion = false
    private var previewWanted = false
    private val shownEffects = MutableStateFlow(EffectSettings())
    private val stage = MutableStateFlow(StageNow())
    private var openingJob: Job? = null
    private var draining: Job? = null
    private val spam = SpamWatch()

    /** 迷惑かもしれないコメント（F-10）。選ぶだけで、消すのは配信者。 */
    val suspects: StateFlow<List<SpamSuspect>> = spam.suspects

    private val shown = MutableStateFlow(scenes.collection.value.active)

    /** 映像に出している場面。端末・遠隔設定で使えないものは除き、オープニングなどの重ねたものを入れてある。 */
    val shownScene: StateFlow<Scene> = shown.asStateFlow()
    private val reaction = MutableStateFlow<Reaction?>(null)
    private val alerts = AlertQueue(
        layer = { shown.value.layers.firstNotNullOfOrNull { it as? Layer.Alert } },
        // 続けて落ちたときに二度鳴らさないように、1秒のまとめを待たずに書く。
        onTurn = { event ->
            session?.let { live ->
                live.record?.let { record ->
                    record.alerted(event)
                    live.jobs.launch { record.flush() }
                }
            }
        },
    )
    private val totals = MutableStateFlow<SessionInsights?>(null)

    /** いまの枠の投げ銭・加入の合計。途中で落ちて続けたときは、前の分も入る。まだ無ければ null。 */
    val supportTotals: StateFlow<SessionInsights?> = totals.asStateFlow()

    init {
        scope.launch {
            combine(fetchedRemote, current.map { it.isOnAir }.distinctUntilChanged()) { config, onAir -> config.takeUnless { onAir } }
                .collect { if (it != null) fixedRemote.value = it }
        }
        scope.launch { engine.state.collect { s -> current.update { it.copy(engine = s) } } }
        scope.launch { engine.problems.collect { p -> current.update { it.copy(problems = p.active) } } }
        scope.launch { engine.stats.collect { s -> current.update { it.copy(micPeak = s.micPeak, bgmFailed = s.bgmFailed, reducedVideo = s.reducedVideo) } } }
        scope.launch { engine.inset.collect { s -> current.update { it.copy(inset = s) } } }
        scope.launch { engine.recording.collect(::onRecording) }
        scope.launch {
            combine(scenes.collection, stage, settings.map { it.standbyImageId }.distinctUntilChanged(), remote) { all, now, standby, config ->
                all.shown(now, standby, config, engine.capabilities)
            }.distinctUntilChanged().collect {
                shown.value = it
                engine.setScene(it)
            }
        }
        scope.launch {
            combine(settings.map { it.effects }, remote) { effects, config ->
                if (config.isOn(Feature.BEAUTY)) effects else EffectSettings()
            }.distinctUntilChanged().collect {
                shownEffects.value = it
                engine.setEffects(it)
            }
        }
        scope.launch {
            val quality = current.map { it.quality }.distinctUntilChanged()
            combine(quality, suggested, shownEffects, shown, engine.inset) { now, suggestion, effects, scene, inset ->
                if (now == null || suggestion == null) emptySet() else heatCuts(now, suggestion.config.target, effects, scene, inset)
            }.distinctUntilChanged().collect { cuts -> current.update { it.copy(heat = cuts) } }
        }
        // 手で決めるのを止められたら、いまの分も自動に戻す。
        scope.launch { remote.collect { if (!it.isOn(Feature.MANUAL_CAMERA)) changeCamera { now -> now } } }
        scope.launch {
            settings.map { it.stabilization }.distinctUntilChanged().collect { on -> changeCamera { it.copy(stabilization = on) } }
        }
        scope.launch {
            combine(settings, remote, device.state.map { it.inCall }.distinctUntilChanged()) { s, config, inCall ->
                (s.muteDuringCalls && inCall) to s.bgm.takeIf { config.isOn(Feature.BGM) && it.tracks.isNotEmpty() }?.let {
                    BgmSettings(it.tracks.map { track -> track.uri.toUri() }, it.volume, it.loop, it.duckWhileSpeaking)
                }
            }.distinctUntilChanged().collect { (mutedByCall, bgm) ->
                current.update { it.copy(mutedByCall = mutedByCall, audio = it.audio.copy(bgm = bgm)) }
                pushAudio()
            }
        }
        scope.launch {
            combine(settings.map { it.sound }, remote) { sound, config ->
                sound.copy(
                    noiseReduction = sound.noiseReduction && config.isOn(Feature.NOISE_REDUCTION),
                    microphone = sound.microphone.takeIf { config.isOn(Feature.EXTERNAL_MIC) },
                )
            }.distinctUntilChanged().collect(::showSound)
        }
        scope.launch {
            combine(parts.chat?.pinned ?: flowOf(null), alerts.current, flowingComments(), caption, reaction) { pinned, alert, comments, words, reaction ->
                OverlayContent(pinned, alert, comments = comments, caption = words, reaction = reaction)
            }.distinctUntilChanged().collect(engine::setOverlay)
        }
    }

    /** 映像に流すコメント（F-26）。置いていないあいだは、コメントの更新を追わない。 */
    @OptIn(ExperimentalCoroutinesApi::class)
    private fun flowingComments(): Flow<List<ChatEvent>> {
        val chat = parts.chat ?: return flowOf(emptyList())
        return shown.map { scene -> scene.layers.firstNotNullOfOrNull { (it as? Layer.Comments)?.takeIf(Layer::visible) }?.maxCount ?: 0 }
            .distinctUntilChanged()
            .flatMapLatest { count -> if (count == 0) flowOf(emptyList()) else chat.display.map { it.events.takeLast(count) } }
    }

    /** 話した言葉の字幕（F-21）。null で消す。 */
    fun showCaption(words: String?) {
        caption.value = words
    }

    /** 迷惑ではないと分かった。もう挙げない。 */
    fun notSpam(event: ChatEvent.Text) = spam.dismiss(event)

    // ---- 準備

    /** 画面が前に出た・許可が下りた・向きや画質を変えたときに呼ぶ。配信中は何もしない。 */
    fun openPreview() {
        scope.launch {
            previewWanted = true
            transition.withLock { if (!current.value.isOnAir) prepareEngine() }
        }
    }

    /** 画面が後ろに回ったときに呼ぶ。配信中でなければ、カメラとマイクを放す。 */
    fun closePreview() {
        scope.launch {
            previewWanted = false
            transition.withLock { if (!current.value.isOnAir) releaseEngine() }
        }
    }

    /** 自動の提案を使わず、設定した画質で始める。次の配信からはまた提案する。 */
    fun useOwnSettings() {
        ignoreSuggestion = true
        openPreview()
    }

    private suspend fun prepareEngine(): Boolean {
        if (!device.hasCameraAndMicrophone()) return false
        val setting = settings.first().limitedBy(remote.value)
        scenes.update { it.activeFor(setting.orientation) }
        val suggestion = suggest(setting)
        val config = EngineConfig(
            orientation = setting.orientation,
            // 準備の画面では、熱くても映りを見せる。
            quality = startController(suggestion.config).state.copy(preview = PreviewMode.FULL),
            keyFrameIntervalSec = setting.keyFrameIntervalSec,
            codec = setting.codecFor(remote.value, engine.capabilities),
            animatedImages = remote.value.isOn(Feature.MOTION),
        )
        if (config == preparedFor && engine.state.value == EngineState.Ready) return true
        releaseEngine()
        engine.prepare(config)
        preparedFor = config
        current.update { it.copy(quality = config.quality) }
        return engine.state.value == EngineState.Ready
    }

    /** いまの熱を先に渡しておく。熱い端末で始めた直後に、解像度を変えて画が乱れるのを避ける。 */
    private fun startController(config: QualityConfig): QualityController {
        val now = device.state.value
        return parts.newQualityController(config).also {
            it.accept(ThermalInput(parts.clock.monotonicMs(), now.thermal, headroom = null, batteryC = now.batteryC))
        }
    }

    private suspend fun releaseEngine() {
        if (engine.state.value != EngineState.Idle) engine.release()
        preparedFor = null
        // ライトは、次に開いたときに点いたままにしない。
        if (current.value.camera.torch) changeCamera { it.copy(torch = false) }
    }

    private fun AppSettings.delayMs(): Long = if (remote.value.isOn(Feature.STREAM_DELAY)) delaySec * 1_000L else 0

    /** 提案のうち使うのは画質だけ。よく使う場面と補正（仕様5章）は、最後に使った設定を黙って上書きしてしまうので当てない。 */
    private suspend fun suggest(setting: AppSettings): StartSuggestion {
        val decision = remote.value.decision
        val own = StartSuggestion(
            QualityConfig(
                target = setting.quality,
                minBitrateKbps = minOf(MIN_KBPS, setting.quality.videoBitrateKbps),
                widgetFps = decision.widgetFps,
                thermal = decision.thermal,
            ),
        )
        val result = if (ignoreSuggestion || !remote.value.isOn(Feature.PERSONALIZATION)) {
            own
        } else {
            val now = device.state.value
            parts.personalizer(decision).suggest(
                parts.profileStore.load(),
                StartContext(
                    network = now.network ?: NetworkKind.OTHER,
                    batteryC = now.batteryC,
                    charging = now.charging == true,
                    userTarget = setting.quality,
                ),
            )
        }
        // 溜めておける量に合わせる。始めてから捨てるより、始めに少し下げるほうがよい。
        val limited = result.copy(config = StreamDelay.limit(result.config, setting.delayMs()))
        suggested.value = limited
        return limited
    }

    // ---- 開始と終了

    /** 配信を始める。画面が前にあるときだけ呼ぶ（OS が、裏からのカメラの開始を断るため）。 */
    fun start(request: StartRequest) {
        if (current.value.isOnAir || startJob?.isActive == true) return
        current.update { it.copy(stage = Stage.STARTING, startFailure = null, apiProblem = false) }
        startJob = scope.launch { transition.withLock { startLocked(request) } }.also { job ->
            // 準備の順番を待っているあいだにやめると、上の中身は1行も動かない。
            job.invokeOnCompletion { if (current.value.stage == Stage.STARTING) leaveUnstarted() }
        }
    }

    private fun leaveUnstarted() {
        current.update { it.copy(stage = Stage.PREPARING) }
        scope.launch { transition.withLock { if (!current.value.isOnAir) afterStop() } }
    }

    /** 始まる前にやめる。 */
    fun cancelStart() {
        if (current.value.stage == Stage.STARTING) startJob?.cancel()
    }

    /** 前面サービスを OS に断られた。 */
    fun onForegroundRefused() {
        scope.launch {
            if (current.value.stage != Stage.STARTING) return@launch
            startJob?.cancelAndJoin()
            current.update { it.copy(startFailure = StartFailure.BACKGROUND) }
        }
    }

    fun dismissStartFailure() = current.update { it.copy(startFailure = null) }

    fun recapShown() = current.update { it.copy(finishedRecapId = null) }

    /**
     * 配信を終える。[completeBroadcast] が false なら、この端末だけ止めて配信枠を残す（別の端末で続けるため）。
     * 遅らせて送っているとき、[sendRest] なら撮るのだけを終え、溜めた残りを送り切ってから終える。
     */
    fun end(completeBroadcast: Boolean, sendRest: Boolean = false) {
        scope.launch {
            transition.withLock {
                val live = session ?: return@withLock
                try {
                    endLocked(live, completeBroadcast, sendRest)
                } catch (e: RuntimeException) {
                    currentCoroutineContext().ensureActive()
                    Log.e(TAG, "終える途中の失敗: ${e.javaClass.name}")
                    letGo(live)
                }
            }
        }
    }

    /**
     * 終える途中で部品が思わぬ失敗をした。終わらない「終えています」とカメラを残さないように、全部を手放す。
     * 記録は消さないので、まとめは、次に開いたときの「途中で止まっています」から作られる。
     */
    private suspend fun letGo(live: Session) {
        live.stopJobs()
        live.record?.flush()
        parts.chat?.stop()
        engine.removeSink(live.publisher)
        live.publisher.close()
        session = null
        foreground.leave()
        leaveStage(recapId = null)
        releaseEngine()
    }

    /** 残りを送り切るのをやめて、すぐ終える。 */
    fun skipRest() {
        draining?.cancel()
    }

    /** 撮るのを終え、溜めた残りを送り切る。接続の見張りは動かしたままなので、途中で切れてもつなぎ直す。 */
    private suspend fun sendRest(live: Session, delayed: DelayedPublisher) {
        live.engineWatch?.cancelAndJoin()
        engine.stop()
        current.update { it.copy(sendingRest = true) }
        val job = live.jobs.launch { delayed.drain() }
        draining = job
        job.join()
        draining = null
        current.update { it.copy(sendingRest = false) }
    }

    private suspend fun startLocked(request: StartRequest) {
        try {
            val failure = try {
                begin(request)
            } catch (e: LiveApiException) {
                e.toStartFailure()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // 部品の思わぬ失敗で、アプリごと落とさない。何が起きたかだけを残す（中身には、送り先が入ることがある）。
                Log.e(TAG, "始められない: ${e.javaClass.name}")
                StartFailure.OTHER
            }
            if (failure == null) return
            abandonStart()
            current.update { it.copy(stage = Stage.PREPARING, startFailure = failure) }
            afterStop()
        } catch (e: CancellationException) {
            withContext(NonCancellable) {
                abandonStart()
                current.update { it.copy(stage = Stage.PREPARING) }
                afterStop()
            }
            throw e
        }
    }

    private suspend fun afterStop() {
        if (previewWanted) prepareEngine() else releaseEngine()
    }

    /** 始められたら null。 */
    private suspend fun begin(request: StartRequest): StartFailure? {
        if (!device.hasCameraAndMicrophone()) return StartFailure.PERMISSION
        if (!foreground.enter()) return StartFailure.BACKGROUND
        if (!prepareEngine()) return engine.state.value.toStartFailure()

        val setting = settings.first()
        val (target, broadcast) = resolve(request) ?: return StartFailure.NO_STREAM_KEY
        val id = UUID.randomUUID().toString()
        val nowDevice = device.state.value
        val config = checkNotNull(suggested.value).config
        val live = Session(
            target = target,
            api = parts.liveApi.takeIf { broadcast != null },
            publisher = parts.newPublisher(setting.delayMs()),
            quality = startController(config),
            log = parts.sessionLogs.create(
                SessionHeader(
                    sessionId = id,
                    startedAtEpochMs = parts.clock.epochMs(),
                    deviceModel = Build.MODEL,
                    osVersion = "Android ${Build.VERSION.RELEASE}",
                    appVersion = BuildConfig.VERSION_NAME,
                    remoteRevision = remote.value.decision.revision,
                ),
            ),
            outcome = OutcomeRecorder(parts.clock.monotonicMs(), parts.clock.epochMs(), config.target, charging = nowDevice.charging == true),
            startedAtMs = parts.clock.monotonicMs(),
            title = broadcast?.title.orEmpty(),
            clock = parts.clock,
            parent = scope,
        )
        session = live
        current.update {
            it.copy(broadcast = broadcast, viewers = null, likes = null, publicLive = null, publish = PublishState.Connecting, quality = live.quality.state)
        }
        live.jobs.launch { live.publisher.keyFrameRequests.collect { engine.requestKeyFrame() } }
        engine.applyQuality(live.quality.state)
        engine.addSink(live.publisher)
        val opening = scenes.collection.value.openingFor(setting.orientation).takeIf { request !is StartRequest.Continue && remote.value.isOn(Feature.PLAYLIST) }
        if (opening != null) stage.update { it.copy(sceneId = opening.sceneId) }
        val format = FormatWatch().takeIf { checkNotNull(preparedFor).codec == VideoCodec.HEVC }
        format?.let(engine::addSink)
        // 送り先を決めているあいだ（通信で数秒）にも、カメラや GPU は失われる。
        engine.start()
        if (engine.state.value !is EngineState.Running) return engine.state.value.toStartFailure()
        if (format != null) {
            withTimeoutOrNull(FORMAT_WAIT_MS) { format.await() }
            engine.removeSink(format)
        }
        live.publisher.start(target)
        live.jobs.launch { live.publisher.state.collect { state -> current.update { it.copy(publish = state) } } }
        live.delayed?.let { delayed ->
            live.jobs.launch { delayed.progress.collect { progress -> current.update { it.copy(delay = progress) } } }
        }

        val (video, reached) = combine(engine.state, live.publisher.state, ::Pair).first { (video, sending) ->
            video is EngineState.Failed || sending is PublishState.Live || sending is PublishState.Failed
        }
        if (video is EngineState.Failed) return video.toStartFailure()
        if (reached is PublishState.Failed) return reached.cause.toStartFailure()

        val record = history.begin(
            SessionStart(
                header = live.log.header,
                destination = if (broadcast == null) Destination.STREAM_KEY else Destination.ACCOUNT,
                orientation = setting.orientation,
                target = config.target,
                titleInput = (request as? StartRequest.NewBroadcast)?.title,
                broadcast = broadcast,
            ),
        )
        // 始めているあいだにログアウトした。消したものを、書き戻さない。
        if (live.signedOut) record.forgetYouTube()
        live.record = record
        madeBroadcastId?.let { broadcasts.used(it) }
        madeBroadcastId = null
        live.jobs.launch { record.run() }
        current.update { it.copy(stage = Stage.LIVE, startedAtMs = parts.clock.monotonicMs()) }
        live.mark(MarkKind.STREAM_STARTED)
        remote.value.decision.ignored.takeIf { it.isNotEmpty() }?.let { live.mark(MarkKind.ERROR, "remote: ${it.joinToString()}") }
        run(live, broadcast)
        if (request is StartRequest.NewBroadcast && broadcast != null) live.jobs.launch { finishSetup(broadcast.id, request) }
        if (opening != null) runOpening(live, opening.durationMs)
        if (setting.autoRecord) startRecording()
        return null
    }

    /** 決めた長さだけオープニングを映し、本編へ移る（F-22）。場面を選び直したら、すぐ移る。 */
    private fun runOpening(live: Session, durationMs: Long) {
        current.update { it.copy(openingEndsAtMs = parts.clock.monotonicMs() + durationMs) }
        openingJob = live.jobs.launch {
            withTimeoutOrNull(durationMs) { scenes.collection.map { it.activeSceneId }.distinctUntilChanged().drop(1).first() }
            leaveOpening()
        }
    }

    /** オープニングを切り上げて、本編へ移る。 */
    fun endOpening() {
        openingJob?.cancel()
        leaveOpening()
    }

    private fun leaveOpening() {
        openingJob = null
        stage.update { it.copy(sceneId = null) }
        current.update { it.copy(openingEndsAtMs = null) }
    }

    /** 配信1回だけの操作を、元に戻す。 */
    private fun clearStage() {
        openingJob = null
        reaction.value = null
        stage.value = StageNow()
        current.update { it.copy(cameraOff = false, openingEndsAtMs = null, drawing = emptyList(), delay = null) }
    }

    /** 送り先を決める。配信キーが無ければ null。 */
    private suspend fun resolve(request: StartRequest): Pair<PublishTarget, Broadcast?>? {
        if (request is StartRequest.StreamKey) return keys.load()?.let { PublishTarget(streamKey = it) to null }
        val api = parts.liveApi ?: throw LiveApiException(LiveApiError.UNAUTHORIZED)
        val broadcast = when (request) {
            is StartRequest.NewBroadcast -> {
                val new = NewBroadcast(request.title, request.privacy, request.madeForKids, description = request.setup.description)
                broadcasts.create(new).also { made ->
                    madeBroadcastId = made.id
                    val problems = parts.studio?.let { BroadcastSetups(it).beforeStart(made.id, request.setup) }.orEmpty()
                    current.update { it.copy(setupProblems = problems) }
                }
            }
            is StartRequest.Continue -> {
                // 前に消せなかった空の枠を、一覧から選んで始めることもある。
                broadcasts.used(request.broadcastId)
                api.broadcast(request.broadcastId).let { if (it.autoStop) keepOpen(api, it) else it }
            }
        }
        if (broadcast.status == BroadcastStatus.COMPLETE || broadcast.status == BroadcastStatus.REVOKED) {
            throw LiveApiException(LiveApiError.INVALID_TRANSITION, "complete")
        }
        val bound = broadcast.boundStreamId
        // 続きからのときは、枠に結ばれている入口をそのまま使う。結び替えると、見ている人の再生が切れる。
        val stream = if (bound != null) api.stream(bound) else api.reusableStream()
        val ready = if (bound != null) broadcast else api.bind(broadcast.id, stream.id)
        return PublishTarget(stream.rtmpsUrl, stream.streamKey) to ready
    }

    /** ほかで作った枠の自動終了を切る。切れなくても配信はできるので、始めるのは止めない。 */
    private suspend fun keepOpen(api: LiveApi, broadcast: Broadcast): Broadcast = try {
        api.disableAutoStop(broadcast.id)
    } catch (e: LiveApiException) {
        if (e.error == LiveApiError.UNAUTHORIZED) throw e
        broadcast
    }

    /** 配信中でも変えられる設定を、裏で当てる。 */
    private suspend fun finishSetup(id: String, request: StartRequest.NewBroadcast) {
        val problems = parts.studio?.let { BroadcastSetups(it).afterStart(id, request.setup, request.thumbnail) }.orEmpty()
        if (problems.isNotEmpty()) current.update { it.copy(setupProblems = it.setupProblems + problems) }
    }

    fun dismissSetupProblems() = current.update { it.copy(setupProblems = emptySet()) }

    private fun run(live: Session, broadcast: Broadcast?) {
        live.jobs.launch { markConnection(live) }
        live.jobs.launch { keepSending(live) }
        live.engineWatch = live.jobs.launch { watchEngine(live) }
        live.jobs.launch { everySecond(live) }
        live.jobs.launch { device.networkChanges.collect { live.publisher.onNetworkChanged() } }
        live.jobs.launch {
            device.state.map { it.thermal }.distinctUntilChanged().drop(1).collect { measureHeat(live) }
        }
        live.jobs.launch {
            scenes.collection.map { it.activeSceneId }.distinctUntilChanged().drop(1).collect { live.mark(MarkKind.SCENE_CHANGED) }
        }
        val api = live.api
        if (api != null && broadcast != null) {
            live.jobs.launch { keepBroadcastLive(live, api, broadcast.id) }
            parts.studio?.let { live.jobs.launch { watchStatistics(live, it, broadcast.id) } }
        } else if (parts.publicChat == null) {
            return
        }
        val chat = parts.chat ?: return
        parts.publicChat?.use(broadcast == null)
        live.jobs.launch { alerts.run() }
        spam.clear()
        // 公開の配信を読んでいるだけのときは、消すことも止めることもできないので、選び出さない。
        if (broadcast != null) live.jobs.launch { chat.batches("spam").collect(spam::accept) }
        live.jobs.launch { chat.hidden.collect { people -> spam.hide(people.mapTo(HashSet()) { it.channelId }) } }
        live.jobs.launch { chat.batches("support").collect { receive(live, chat, it.events) } }
        live.jobs.launch {
            current.map { it.publicLive }.distinctUntilChangedBy { it?.videoId }.collectLatest { if (it != null) watchPublic(live, it) }
        }
        live.jobs.launch {
            combine(current.distinctUntilChangedBy { it.chatId }, remote) { now, config ->
                now.chatId.takeIf { config.isOn(Feature.CHAT) && (now.publicLive == null || config.isOn(Feature.PUBLIC_CHAT)) }
            }.distinctUntilChanged().collect { id -> if (id != null) chat.start(id, earlierSupport(live)) else chat.stop() }
        }
        live.jobs.launch {
            // 1回のやり直しはすぐ直ることが多いので、続いたときだけ知らせる。
            chat.state.map { it.connection == ChatConnection.RETRYING }.distinctUntilChanged().collectLatest { retrying ->
                if (retrying) delay(CHAT_STALLED_MS)
                current.update { it.copy(chatStalled = retrying) }
            }
        }
        live.jobs.launch {
            chat.state.map { it.connection }.distinctUntilChanged().collect {
                if (it == ChatConnection.QUOTA_EXHAUSTED || it == ChatConnection.AUTH_REQUIRED) {
                    live.mark(MarkKind.CHAT_STOPPED, it.name)
                }
            }
        }
    }

    /** 隠している人の投げ銭は、映像に出さない。 */
    private fun ChatEvent.isHidden(chat: ChatHub): Boolean = authorOrNull?.let { who -> chat.hidden.value.any { it.channelId == who.channelId } } == true

    /** 届いた順に、書いて、数えて、鳴らす。 */
    private fun receive(live: Session, chat: ChatHub, events: List<ChatEvent>) {
        live.record?.chat(events)
        live.insights.accept(events, parts.clock.epochMs())
        val support = events.filterIsInstance<ChatEvent.Support>()
        if (support.isEmpty()) return
        support.forEach(live.support::restore)
        totals.value = live.support.snapshot()
        val (hidden, shown) = support.filter { it.publishedAtMs >= live.alertsSinceMs }.partition { it.isHidden(chat) }
        hidden.forEach { live.record?.alerted(it) }
        alerts.offer(shown)
    }

    /**
     * いま読む枠で、前に受け取ったもの。途中で落ちて続けたときと、コメントを読み直したときに、一覧と合計を戻し、二度鳴らさない。
     * 落ちる前に知らせ終えていなかった分のうち、この回に入ってから送られたものは、ここで鳴らす。
     */
    private suspend fun earlierSupport(live: Session): EarlierSupport {
        val id = current.value.run { broadcast?.id ?: publicLive?.videoId } ?: return EarlierSupport()
        live.record?.flush()
        val earlier = history.earlier(id)
        live.support = InsightsRecorder(0).also { all -> earlier.support.events.forEach(all::restore) }
        totals.value = live.support.snapshot().takeUnless { it.isEmpty }
        alerts.remember(earlier.support.events)
        // 読み直しただけのときは、もう順番を待っている。
        if (live.readIds.add(id)) alerts.offer(earlier.waiting.filter { it.publishedAtMs >= live.alertsSinceMs })
        return earlier.support
    }

    private suspend fun abandonStart() {
        val live = session
        session = null
        if (live != null) {
            live.stopJobs()
            engine.removeSink(live.publisher)
            live.publisher.stop()
            live.publisher.close()
            engine.stop()
            live.log.finish()
            parts.sessionLogs.delete(live.id)
            live.record?.discard()
        }
        // 映像を止めてから消す。届いていると、消しているあいだに始まる。
        madeBroadcastId?.let(broadcasts::discard)
        madeBroadcastId = null
        foreground.leave()
        clearStage()
        current.update { it.copy(publish = PublishState.Idle, broadcast = null, startedAtMs = null, setupProblems = emptySet()) }
    }

    private suspend fun endLocked(live: Session, completeBroadcast: Boolean, sendRest: Boolean) {
        current.update { it.copy(stage = Stage.ENDING) }
        val recording = finishRecording()
        if (sendRest && live.delayed != null) sendRest(live, live.delayed)
        live.stopJobs()
        parts.chat?.stop()
        live.mark(MarkKind.STREAM_STOPPED)
        engine.removeSink(live.publisher)
        live.publisher.stop()
        live.publisher.close()
        engine.stop()
        // 映像を止めてから枠を閉じる。先に閉じると、切られたと見てつなぎ直しに行く。
        val broadcastId = current.value.broadcast?.id
        val leftOpen = completeBroadcast && live.api != null && broadcastId != null && !complete(live.api, broadcastId)
        val summary = live.log.finish()
        val recap = Recap(
            summary = summary,
            title = current.value.broadcast?.title ?: live.title,
            watchUrl = current.value.run { broadcast?.watchUrl ?: publicLive?.watchUrl },
            recordings = (live.recordings + recording?.files.orEmpty()).map(File::getPath).distinct(),
            recordingInterrupted = live.recordingInterrupted || recording?.failure != null,
            leftOpenBroadcastId = broadcastId.takeIf { leftOpen },
            insights = live.insights.snapshot().takeUnless { it.isEmpty },
        )
        live.record?.finish(if (live.signedOut) recap.withoutYouTube() else recap)
        if (live.signedOut) parts.sessionLogs.forgetYouTube(Long.MAX_VALUE)
        if (remote.value.isOn(Feature.PERSONALIZATION)) learn(live)
        session = null
        foreground.leave()
        leaveStage(recap.id)
        releaseEngine()
    }

    private fun leaveStage(recapId: String?) {
        spam.clear()
        totals.value = null
        clearStage()
        ignoreSuggestion = false
        current.update {
            it.copy(
                stage = Stage.PREPARING,
                publish = PublishState.Idle,
                startedAtMs = null,
                broadcast = null,
                viewers = null,
                likes = null,
                publicLive = null,
                setupProblems = emptySet(),
                sentKbps = 0,
                micMuted = false,
                finishedRecapId = recapId,
                apiProblem = false,
                sendingRest = false,
                chatStalled = false,
            )
        }
        // 広い絵のまま次の準備に戻ると、もう1つのカメラの小窓が動かない。
        changeCamera { it.copy(zoom = 1f) }
        pushAudio()
    }

    /** 終えるときに閉じられなかった配信枠を、もう一度閉じに行く。閉じられたら true。 */
    suspend fun completeLeftOpen(recap: Recap): Boolean {
        val api = parts.liveApi ?: return false
        val id = recap.leftOpenBroadcastId ?: return true
        if (!complete(api, id)) return false
        history.completed(id)
        return true
    }

    // ---- 途中で落ちたあと

    /** 途中で落ちた、続けられる配信があれば返す。 */
    suspend fun interrupted(): OpenSession? {
        // 終えている途中の回は、まだ「配信中」の印が付いている。
        if (current.value.isOnAir || session != null) return null
        val open = history.interrupted() ?: return null
        // 枠の記録が、期限かログアウトで消えている。どの枠に続けるかが分からない。
        if (open.destination == Destination.ACCOUNT && open.broadcastId == null) {
            keepInterrupted(open)
            // 配信中にログアウトしてから落ちた回は、計測に数が残っている。
            parts.sessionLogs.forgetYouTube(open.sessionId)
            return null
        }
        return open
    }

    /** 落ちた配信のまとめを、残っている記録から作って残す。続けるとき・やめるときの両方で、先に呼ぶ。 */
    suspend fun keepInterrupted(interrupted: OpenSession) {
        val files = recordingDirectory.listFiles().orEmpty()
            // 書きかけ（.part）は再生できず、次の録画を始めるときに消える。
            .filter { it.isFile && it.extension == "mp4" && it.lastModified() >= interrupted.startedAtEpochMs }
            .sortedBy(File::lastModified)
        history.closeInterrupted(interrupted.sessionId, parts.sessionLogs.summary(interrupted.sessionId), files)
    }

    // ---- YouTube から受け取ったものを消す（仕様8章）

    /** 期限の来たものを消してから、まとめを出す。アプリを開いたとき・まとめを開く前・1日1回の裏の処理で呼ぶ。配信中は何もしない。 */
    suspend fun forgetExpired() {
        if (current.value.isOnAir || session != null) return
        history.tidy()
        broadcasts.forgetExpired()
        val now = parts.clock.epochMs()
        parts.sessionLogs.forgetYouTube(now - HistoryStore.KEEP_YOUTUBE_MS, now + HistoryStore.CLOCK_SLACK_MS)
    }

    /** ログアウトした。ログインして受け取ったものを、すぐ全部消す。配信中なら、この回にもう書かない。消せなければ false。 */
    suspend fun forgetAccount(): Boolean {
        broadcasts.forgetYouTube()
        val live = session
        if (live?.api != null) {
            live.signedOut = true
            live.record?.forgetYouTube()
            totals.value = null
        }
        return history.forgetAccount().also { forgetLogs(live) }
    }

    /** ログインなしで受け取ったものも消す。配信中は呼ばない。 */
    suspend fun forgetYouTube(): Boolean {
        broadcasts.forgetYouTube()
        return history.forgetYouTube().also { forgetLogs(session) }
    }

    /** 書いている途中の回の計測には触らない。終えたときに消す。 */
    private suspend fun forgetLogs(live: Session?) {
        val current = live?.log?.header?.startedAtEpochMs ?: Long.MAX_VALUE
        parts.sessionLogs.forgetYouTube(current, current)
    }

    private suspend fun complete(api: LiveApi, id: String): Boolean {
        repeat(COMPLETE_ATTEMPTS) { attempt ->
            try {
                withTimeoutOrNull(API_TIMEOUT_MS) { api.complete(id) }?.let { return true }
            } catch (e: LiveApiException) {
                if (e.error != LiveApiError.TRANSIENT && e.error != LiveApiError.RATE_LIMITED) return false
            }
            if (attempt < COMPLETE_ATTEMPTS - 1) delay(2_000)
        }
        return false
    }

    private suspend fun learn(live: Session) {
        try {
            val profile = parts.profileStore.load()
            val outcome = live.outcome.finish(parts.clock.monotonicMs(), live.sceneUse.longest, live.effectUse.longest ?: EffectSettings())
            val next = parts.personalizer(remote.value.decision).learn(profile, outcome)
            if (next != profile) parts.profileStore.save(next)
        } catch (_: IOException) {
            // 録画で空きが無くなったときなど。学べなくても、終える手順は続ける。
            Log.w(TAG, "学んだ内容を残せない")
        }
    }

    // ---- 配信中の見張り

    private suspend fun markConnection(live: Session) {
        var lost = false
        live.publisher.state.collect { state ->
            when (state) {
                is PublishState.Reconnecting -> if (!lost) {
                    lost = true
                    live.mark(MarkKind.DISCONNECTED, state.cause.name)
                }
                is PublishState.Live -> if (lost) {
                    lost = false
                    live.mark(MarkKind.RECONNECTED)
                }
                is PublishState.Failed -> {
                    if (!lost) live.mark(MarkKind.DISCONNECTED, state.cause.name)
                    lost = true
                }
                else -> Unit
            }
        }
    }

    /**
     * 利用者が終えるまで配信をやめない（F-01）。前の接続が相手側に残っていて断られることもある。
     *
     * 状態は変わったときしか届かない。待っているあいだに「失敗 → 接続中 → 同じ失敗」と進むと何も届かないので、
     * 届いた値で動かず、毎回いまの状態を見る。
     */
    private suspend fun keepSending(live: Session) {
        var wait = RESTART_DELAY_MS
        var startedAtMs = parts.clock.monotonicMs()
        while (true) {
            live.publisher.state.first { it is PublishState.Failed }
            // 断られ続けているあいだは間を延ばす。しばらく送れていたあとと、回線が替わったときは、すぐやり直す。
            if (parts.clock.monotonicMs() - startedAtMs >= STEADY_MS) wait = RESTART_DELAY_MS
            withTimeoutOrNull(wait) { device.networkChanges.first() }
            wait = (wait * 2).coerceAtMost(MAX_RESEND_DELAY_MS)
            startedAtMs = parts.clock.monotonicMs()
            live.sending.withLock {
                if (live.publisher.state.value is PublishState.Failed) live.publisher.start(live.target)
            }
        }
    }

    /** カメラや符号化器が続けられなくなったら、同じ送り先のまま作り直す。動き出してすぐまた失敗しても、続ける。 */
    private suspend fun watchEngine(live: Session) {
        var wait = RESTART_DELAY_MS
        var broken = false
        while (true) {
            // 作り直しの途中で思わぬ失敗をすると、「失敗した」にもならずに止まっている。知らせを待たずに作り直す。
            if (!broken) {
                val failed = engine.state.first { it is EngineState.Failed } as EngineState.Failed
                live.mark(MarkKind.ERROR, failed.cause.name)
            }
            try {
                broken = false
                remake(live)
            } catch (e: RuntimeException) {
                currentCoroutineContext().ensureActive()
                // 見張りが終わると、映像は二度と戻らない。間を空けて、もう一度作り直す。
                Log.w(TAG, "映像の作り直しの失敗: ${e.javaClass.name}")
                broken = true
            }
            if (!broken && engine.state.value is EngineState.Running) {
                // しばらく続けて動いたら、次に失敗したときはすぐ作り直す。
                withTimeoutOrNull(STEADY_MS) { engine.state.first { it is EngineState.Failed } }
                if (engine.state.value !is EngineState.Failed) {
                    wait = RESTART_DELAY_MS
                    continue
                }
            }
            delay(wait)
            wait = (wait * 2).coerceAtMost(MAX_RESTART_DELAY_MS)
        }
    }

    private suspend fun remake(live: Session) {
        engine.release()
        engine.prepare(checkNotNull(preparedFor).copy(quality = live.quality.state))
        if (engine.state.value != EngineState.Ready) return
        live.sending.withLock {
            // 映像の時刻が 0 に戻るので、送信も始め直す。遅らせているときは、溜めた分が消えるので止めない（時刻は中で続きにする）。
            if (live.delayed == null) live.publisher.stop()
            engine.start()
            if (engine.state.value is EngineState.Running && live.publisher.state.value == PublishState.Idle) live.publisher.start(live.target)
        }
        if (live.wantsRecording && engine.state.value is EngineState.Running) startRecording()
    }

    private suspend fun everySecond(live: Session) {
        var count = 0L
        while (true) {
            try {
                tick(live, count)
            } catch (e: RuntimeException) {
                // ここが止まると、熱と回線に合わせて画質を下げる人がいなくなる。1回ぶんだけを諦める。
                Log.w(TAG, "1秒ごとの仕事の失敗: ${e.javaClass.name}")
            }
            count++
            delay(1_000)
        }
    }

    private fun tick(live: Session, count: Long) {
        if (count % HEAT_EVERY_SEC == 0L) measureHeat(live)
        if (count % LOAD_EVERY_SEC == 0L) live.load = device.processLoad()
        val now = parts.clock.monotonicMs()
        val publish = live.publisher.stats.value
        val network = publish.network.copy(atMs = now, connected = publish.network.connected && current.value.publish is PublishState.Live)
        control(live, network)
        live.sceneUse.tick(scenes.collection.value.activeSceneId)
        live.effectUse.tick(shownEffects.value)
        live.markChanges(featuresInUse(live), engine.problems.value.active)
        val sample = sample(live, now, network)
        live.log.append(sample)
        live.record?.sample(sample)
        current.update { it.copy(sentKbps = network.sentKbps) }
    }

    /** 熱と電池に効く機能のうち、いま動かしているもの。 */
    private fun featuresInUse(live: Session): Set<Feature> {
        val now = current.value
        val prepared = checkNotNull(preparedFor)
        return shown.value.featuresInUse() + setOfNotNull(
            Feature.BEAUTY.takeUnless { shownEffects.value.isNeutral },
            Feature.BGM.takeIf { now.audio.bgm != null },
            Feature.NOISE_REDUCTION.takeIf { now.audio.noiseReduction },
            Feature.EXTERNAL_MIC.takeIf { now.audio.microphone != null },
            Feature.MANUAL_CAMERA.takeIf { now.camera.isManual },
            Feature.RECORDING.takeIf { now.recording is RecordingState.On },
            Feature.STREAM_DELAY.takeIf { live.delayed != null },
            Feature.HEVC.takeIf { prepared.codec == VideoCodec.HEVC },
            Feature.HIGH_QUALITY.takeIf { live.quality.state.run { fps > 30 || resolution > Resolution.P1080 } },
        )
    }

    private fun measureHeat(live: Session) {
        val state = device.state.value
        live.headroom = device.headroom()
        control(live, ThermalInput(parts.clock.monotonicMs(), state.thermal, live.headroom, state.batteryC))
    }

    private fun control(live: Session, input: ControlInput) {
        val before = live.quality.state
        val after = live.quality.accept(input)
        live.outcome.accept(input, after, device.state.value.network)
        if (after == before) return
        engine.applyQuality(after)
        live.mark(MarkKind.QUALITY_CHANGED, describe(after))
        current.update { it.copy(quality = after) }
    }

    private fun describe(quality: QualityState) =
        "${quality.thermalLevel} ${quality.resolution.shortSide}p${quality.fps} ${quality.videoBitrateKbps}kbps"

    private fun sample(live: Session, now: Long, network: NetworkInput): MetricSample {
        val state = device.state.value
        val stats = engine.stats.value
        val publish = live.publisher.stats.value
        return MetricSample(
            atMs = now - live.startedAtMs,
            quality = live.quality.state,
            encodedFps = stats.encodedFps,
            sentKbps = network.sentKbps,
            queuedMs = network.queuedMs,
            droppedByEncoder = stats.droppedFrames,
            droppedByNetwork = publish.droppedVideoFrames,
            connected = network.connected,
            network = state.network,
            thermalStatus = state.thermal,
            headroom = live.headroom,
            batteryC = state.batteryC,
            batteryPercent = state.batteryPercent,
            batteryCurrentMa = state.batteryCurrentMa,
            charging = state.charging,
            cpuPercent = live.load?.cpuPercent,
            memoryMb = live.load?.memoryMb,
            chatReceived = if (current.value.chatId == null) 0 else parts.chat?.state?.value?.received ?: 0,
            chatLagMs = if (current.value.chatId == null) null else parts.takeChatLagMs(),
            viewers = current.value.viewers,
        )
    }

    /**
     * 映像が届けば自動で始まる設定で作るが、始まらないことがあるので、始まるまで見届ける。
     * 始まったあとは、YouTube の側で終えられていないかをゆっくり見る。
     */
    private suspend fun keepBroadcastLive(live: Session, api: LiveApi, id: String) {
        while (true) {
            try {
                val now = api.broadcast(id)
                current.update { it.copy(broadcast = now) }
                live.record?.broadcast(now)
                if (now.status == BroadcastStatus.COMPLETE || now.status == BroadcastStatus.REVOKED) return
                live.reachedLive = live.reachedLive || now.status == BroadcastStatus.LIVE
                val streamId = now.boundStreamId
                if (!live.reachedLive && now.status != BroadcastStatus.LIVE_STARTING && streamId != null && api.stream(streamId).status == IngestStatus.ACTIVE) {
                    val started = api.goLive(id)
                    current.update { it.copy(broadcast = started) }
                    live.reachedLive = started.status == BroadcastStatus.LIVE
                }
            } catch (e: LiveApiException) {
                live.mark(MarkKind.ERROR, e.error.name)
                if (e.error == LiveApiError.QUOTA_EXCEEDED || e.error == LiveApiError.UNAUTHORIZED) {
                    current.update { it.copy(apiProblem = true) }
                    return
                }
            }
            delay(if (live.reachedLive) BROADCAST_CHECK_MS else GO_LIVE_POLL_MS)
        }
    }

    /** 見ている人の数と高評価。割り当てが減ってきたら、コメントを読む分を残すために間を広げる。 */
    private suspend fun watchStatistics(live: Session, api: StatisticsApi, id: String) = keepReading {
        val now = api.statistics(id)
        current.update { it.copy(viewers = now.viewers, likes = now.likes) }
        count(live, now.viewers, now.likes)
    }

    private suspend fun watchPublic(live: Session, public: PublicLive) {
        val api = parts.publicChat ?: return
        show(live, public.concurrentViewers)
        keepReading { show(live, api.find(public.videoId).concurrentViewers) }
    }

    private fun show(live: Session, viewers: Long?) {
        current.update { it.copy(viewers = viewers) }
        count(live, viewers, likes = null)
    }

    private fun count(live: Session, viewers: Long?, likes: Long?) {
        live.insights.statistics(parts.clock.epochMs(), viewers, likes)
        live.record?.statistics(viewers, likes)
    }

    private val pacer = QuotaPacer()

    private suspend fun keepReading(read: suspend () -> Unit) {
        while (true) {
            delay(pacer.statisticsPeriodMs(parts.chat?.state?.value?.quotaRemaining ?: Int.MAX_VALUE))
            try {
                read()
            } catch (e: LiveApiException) {
                if (e.error == LiveApiError.QUOTA_EXCEEDED) return
            }
        }
    }

    /** 配信キーで配信しているときに、公開の配信の URL からコメントを読み始める（F-35）。探せなければ [LiveApiException]。 */
    suspend fun readPublicChat(urlOrId: String): PublicLive? {
        val api = parts.publicChat ?: return null
        val found = api.find(urlOrId)
        if (found.liveChatId == null) return null
        // 読み始める前に、どの枠の分かを決めておく。
        session?.takeIf { it.api == null }?.record?.watch(found)
        current.update { if (it.stage == Stage.LIVE && it.broadcast == null) it.copy(publicLive = found) else it }
        return found
    }

    fun stopPublicChat() = current.update { it.copy(publicLive = null, viewers = null) }

    // ---- 配信中の操作

    /** 保存せずに見せるだけ。つまみを動かしている途中に使う。 */
    fun showEffects(effects: EffectSettings) {
        if (remote.value.isOn(Feature.BEAUTY)) engine.setEffects(effects)
    }

    fun toggleMute() {
        current.update { it.copy(micMuted = !it.micMuted) }
        pushAudio()
    }

    fun flipCamera() {
        resetCamera()
        scope.launch {
            scenes.update { it.withScene(it.active.flippedCamera()) }
            session?.mark(MarkKind.CAMERA_SWITCHED)
        }
    }

    /** [change] で場面を替える。映すカメラが前後で替わったら、[flipCamera] と同じように手の設定を戻す。 */
    suspend fun switchSource(change: suspend () -> Unit) {
        val before = scenes.collection.value.active.camera?.facing
        change()
        val after = scenes.collection.value.active.camera?.facing
        if (after == null || after == before) return
        resetCamera()
        scope.launch { session?.mark(MarkKind.CAMERA_SWITCHED) }
    }

    /** ライトは背面だけなので、切り替えるときに消す。倍率と、手で決めた明るさやピントは、カメラごとに範囲が違う。 */
    private fun resetCamera() = changeCamera { it.automatic().copy(zoom = 1f, torch = false) }

    /** いま映しているカメラでできること。 */
    fun activeCamera(): CameraCapabilities? {
        val facing = scenes.collection.value.active.camera?.facing ?: return null
        return engine.capabilities.cameras.firstOrNull { it.facing == facing }
    }

    fun setZoom(zoom: Float) = changeCamera { it.copy(zoom = zoom) }

    /** 指で広げた・狭めた分。 */
    fun zoomBy(factor: Float) {
        val camera = activeCamera() ?: return
        changeCamera {
            // 広い絵が別のカメラの機種では、またぐたびに開き直しになる。またぐのは倍率のボタンだけにする。
            val least = if (camera.wideIsSeparate && it.zoom >= 1f) 1f else camera.minZoom
            val most = if (camera.wideIsSeparate && it.zoom < 1f) BELOW_ONE else camera.maxZoom
            it.copy(zoom = (it.zoom * factor).coerceIn(least, most))
        }
    }

    /** 小窓を指で動かしている途中。[frame] が null なら、場面のとおりに戻す。 */
    fun showPip(frame: Frame?) = stage.update { it.copy(pipFrame = frame) }

    /** 小窓の位置・大きさ・形を決めて、使っている場面に残す。 */
    fun changePip(change: (Layer.CameraPip) -> Layer.CameraPip) {
        scope.launch {
            scenes.update { it.withScene(it.active.changePip(change)) }
            // 残してから外す。先に外すと、一瞬だけ元の場所に戻る。
            showPip(null)
        }
    }

    /** 小窓の写真を撮り直す・動く映像に戻す。 */
    fun refreshInset() = engine.refreshInset()

    /** この端末で前後のカメラを同時に使えるかを、確かめ直す。準備の画面だけ。 */
    fun recheckInset() = engine.recheckInset()

    fun setExposure(ev: Float) = changeCamera { it.copy(exposureEv = ev) }

    fun setTorch(on: Boolean) = changeCamera { it.copy(torch = on) }

    /** 押したところにピントを合わせて固定する。[x]・[y] は配信の画の中の割合。 */
    fun focusAt(x: Float, y: Float) {
        if (activeCamera()?.hasFocusPoint == true) changeCamera { it.copy(focus = FocusPoint(x.coerceIn(0f, 1f), y.coerceIn(0f, 1f))) }
    }

    fun setIso(iso: Int?) = changeCamera { it.copy(iso = iso) }

    fun setShutter(ns: Long?) = changeCamera { it.copy(shutterNs = ns) }

    fun setWhiteBalance(value: WhiteBalance?) = changeCamera { it.copy(whiteBalance = value) }

    /** ピント・明るさ・色を、自動に戻す。 */
    fun automaticCamera() = changeCamera { it.automatic() }

    /** カメラを隠す・戻す（F-28）。声はそのまま入る。 */
    fun setCameraOff(off: Boolean) {
        stage.update { it.copy(cameraOff = off) }
        current.update { it.copy(cameraOff = off) }
    }

    /** 映像の上に描いた線を差し替える。描き終えた線ごとに呼ぶ。 */
    fun setDrawing(strokes: List<Stroke>) {
        stage.update { it.copy(drawing = strokes) }
        current.update { it.copy(drawing = strokes) }
    }

    /** 感情の効果を1回出す（F-25）。 */
    fun react(kind: ReactionKind) {
        if (remote.value.isOn(Feature.MOTION)) reaction.update { Reaction((it?.id ?: 0) + 1, kind) }
    }

    /** 保存せずに効かせる。つまみを動かしている途中に使う。 */
    fun showSound(sound: SoundSettings) {
        current.update { it.copy(audio = sound.applyTo(it.audio)) }
        pushAudio()
    }

    val microphones: StateFlow<List<MicDevice>> = engine.microphones

    /** 題・公開範囲を変える（F-02）。 */
    fun updateBroadcast(title: String, privacy: Privacy) {
        val live = session ?: return
        val api = live.api ?: return
        val id = current.value.broadcast?.id ?: return
        scope.launch {
            try {
                val updated = api.updateBroadcast(id, title, privacy)
                current.update { it.copy(broadcast = updated, apiProblem = false) }
                live.record?.title(title)
                live.record?.broadcast(updated)
            } catch (_: LiveApiException) {
                current.update { it.copy(apiProblem = true) }
            }
        }
    }

    fun dismissApiProblem() = current.update { it.copy(apiProblem = false) }

    fun toggleRecording() {
        scope.launch {
            if (engine.recording.value is RecordingState.On) {
                session?.wantsRecording = false
                finishRecording()
            } else {
                startRecording()
            }
        }
    }

    private suspend fun startRecording() {
        if (current.value.stage != Stage.LIVE || !remote.value.isOn(Feature.RECORDING)) return
        val setting = settings.first()
        session?.wantsRecording = true
        engine.startRecording(RecordingConfig(recordingDirectory, splitEveryMs = setting.recordSplitMinutes * 60_000L))
    }

    private suspend fun finishRecording(): RecordingState.Finished? {
        if (engine.recording.value is RecordingState.On) engine.stopRecording()
        return engine.recording.value as? RecordingState.Finished
    }

    private fun onRecording(state: RecordingState) {
        val before = current.value.recording
        current.update { it.copy(recording = state) }
        val live = session ?: return
        when (state) {
            is RecordingState.On -> {
                if (before !is RecordingState.On) live.mark(MarkKind.RECORDING_STARTED)
                state.fileName?.let { live.record?.recording(it, state.part, parts.clock.epochMs()) }
            }
            is RecordingState.Finished -> {
                live.recordings += state.files
                live.record?.recorded(state.files)
                val failure = state.failure
                if (failure == null) {
                    live.mark(MarkKind.RECORDING_STOPPED)
                } else {
                    live.recordingInterrupted = true
                    // 空きが無いなど。同じ失敗をくり返さない。
                    live.wantsRecording = false
                    live.mark(MarkKind.RECORDING_FAILED, failure.name)
                }
            }
            RecordingState.Off -> Unit
        }
    }

    private fun changeCamera(change: (CameraControls) -> CameraControls) {
        val manual = remote.value.isOn(Feature.MANUAL_CAMERA)
        current.update { it.copy(camera = change(it.camera).run { if (manual) this else automatic() }) }
        engine.setCameraControls(current.value.camera)
    }

    private fun pushAudio() {
        current.update { it.copy(audio = it.audio.copy(micMuted = it.micMuted || it.mutedByCall)) }
        engine.setAudioControls(current.value.audio)
    }

    private fun EngineState.toStartFailure(): StartFailure = when ((this as? EngineState.Failed)?.cause) {
        EngineFailure.PERMISSION -> StartFailure.PERMISSION
        EngineFailure.CAMERA_BUSY, EngineFailure.CAMERA -> StartFailure.CAMERA
        EngineFailure.MICROPHONE -> StartFailure.MICROPHONE
        EngineFailure.ENCODER, EngineFailure.GPU -> StartFailure.ENCODER
        EngineFailure.FEED, EngineFailure.FACE, null -> StartFailure.OTHER
    }

    private fun PublishFailure.toStartFailure(): StartFailure = when (this) {
        PublishFailure.REJECTED -> StartFailure.REJECTED
        PublishFailure.NETWORK, PublishFailure.TLS, PublishFailure.GAVE_UP -> StartFailure.NETWORK
    }

    private fun LiveApiException.toStartFailure(): StartFailure = when (error) {
        LiveApiError.TRANSIENT -> StartFailure.NETWORK
        LiveApiError.UNAUTHORIZED -> StartFailure.SIGN_IN
        LiveApiError.LIVE_NOT_ENABLED -> StartFailure.LIVE_NOT_ENABLED
        LiveApiError.QUOTA_EXCEEDED, LiveApiError.RATE_LIMITED -> StartFailure.QUOTA
        LiveApiError.INVALID_TRANSITION, LiveApiError.NOT_FOUND -> StartFailure.BROADCAST_ENDED
        LiveApiError.FORBIDDEN, LiveApiError.INVALID_REQUEST -> StartFailure.OTHER
    }

    private companion object {
        const val MIN_KBPS = 1_000
        const val TAG = "LiveController"
        const val RESTART_DELAY_MS = 3_000L

        /** 広いカメラの中で、指で広げられるいちばん大きい倍率。 */
        const val BELOW_ONE = 0.99f

        /** 映像の形が決まるまで。始められずに H.264 へ下げるまでの長さを含む。 */
        const val FORMAT_WAIT_MS = 5_000L

        /** 作り直しが効いたと見てよい長さ。 */
        const val STEADY_MS = 10_000L
        const val LINGER_MS = 5_000L
        const val MAX_RESTART_DELAY_MS = 30_000L

        /** 送り直しは、前の接続が相手に残っているだけのことが多いので、長くは待たない。 */
        const val MAX_RESEND_DELAY_MS = 10_000L
        const val HEAT_EVERY_SEC = 10L

        /** コメントのやり直しがこれだけ続いたら、画面に知らせる。 */
        const val CHAT_STALLED_MS = 30_000L

        /** メモリの測定は重いので、毎秒は測らない。 */
        const val LOAD_EVERY_SEC = 10L
        const val GO_LIVE_POLL_MS = 5_000L
        const val BROADCAST_CHECK_MS = 5 * 60_000L

        const val COMPLETE_ATTEMPTS = 3
        const val API_TIMEOUT_MS = 15_000L
    }
}
