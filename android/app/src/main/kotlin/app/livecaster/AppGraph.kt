package app.livecaster

import android.app.ActivityManager
import android.app.Application
import android.content.Context
import android.os.Build
import androidx.datastore.core.DataStore
import androidx.datastore.core.DataStoreFactory
import androidx.datastore.core.handlers.ReplaceFileCorruptionHandler
import app.livecaster.auth.GoogleAuthSession
import app.livecaster.auth.SignInSession
import app.livecaster.core.companion.CompanionHost
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.metrics.SessionLogDirectory
import app.livecaster.core.remote.Feature
import app.livecaster.core.remote.Platform
import app.livecaster.core.remote.RemoteContext
import app.livecaster.core.youtube.AuthState
import app.livecaster.core.youtube.YOUTUBE_API_ORIGIN
import app.livecaster.data.HistoryStore
import app.livecaster.data.LocalData
import app.livecaster.device.AndroidDeviceMonitor
import app.livecaster.device.DeviceMonitor
import app.livecaster.feedback.FeedbackSender
import app.livecaster.input.AndroidLocalNetworks
import app.livecaster.input.AndroidScreenCapture
import app.livecaster.input.AndroidSpeech
import app.livecaster.input.Captions
import app.livecaster.input.CompanionControl
import app.livecaster.input.CompanionDesk
import app.livecaster.input.CompanionRemote
import app.livecaster.input.ExternalCamera
import app.livecaster.input.LocalNetworks
import app.livecaster.input.ScreenCapture
import app.livecaster.input.ScreenShare
import app.livecaster.input.SpeechRecognition
import app.livecaster.input.companionStatus
import app.livecaster.legal.Consent
import app.livecaster.legal.Legal
import app.livecaster.live.DefaultLiveParts
import app.livecaster.live.ForegroundHost
import app.livecaster.live.LiveController
import app.livecaster.live.LiveParts
import app.livecaster.live.MadeBroadcasts
import app.livecaster.live.ServiceForegroundHost
import app.livecaster.live.Stage
import app.livecaster.media.EngineFailure
import app.livecaster.remote.RemoteConfigRepository
import app.livecaster.scene.SceneRepository
import app.livecaster.store.AndroidKeystoreKey
import app.livecaster.remote.Downloader
import app.livecaster.remote.HttpsDownloader
import app.livecaster.store.AppSettings
import app.livecaster.store.AppSettingsSerializer
import app.livecaster.store.AssetStore
import app.livecaster.store.SecretStore
import app.livecaster.store.StreamKeyStore
import app.livecaster.store.ThumbnailStore
import app.livecaster.store.save
import java.io.File
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** アプリに1つだけ作るもの。試験では中身を差し替えて組み立てる。 */
class AppGraph(
    val context: Context,
    val parts: LiveParts,
    val device: DeviceMonitor,
    val auth: SignInSession?,
    val settings: DataStore<AppSettings>,
    val keys: StreamKeyStore,
    val assets: AssetStore,
    val data: LocalData,
    val remote: RemoteConfigRepository,
    val feedback: FeedbackSender,
    foreground: ForegroundHost,
    /** 1つのスレッドで順に動くもの。 */
    val scope: CoroutineScope,
    directory: File,
    val recordingDirectory: File,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    val network: LocalNetworks = AndroidLocalNetworks(context),
    screenCapture: ScreenCapture = AndroidScreenCapture(context),
    speech: SpeechRecognition = AndroidSpeech(context),
    companionPorts: List<Int> = CompanionHost.DEFAULT_PORTS,
    /** コメントに付いてくる絵を取りに行く口。 */
    val images: Downloader = HttpsDownloader,
    /** このアプリが端末に持つものを全部消して、アプリを終える。断られたら false。 */
    private val eraseApp: () -> Boolean = { context.getSystemService(ActivityManager::class.java).clearApplicationUserData() },
) {
    val legal: Legal by lazy { Legal.read(context.assets) }
    val consent by lazy { Consent(settings, legal.version) }

    /** このアプリの画面が見えているか。 */
    val visible = MutableStateFlow(false)
    val scenes = SceneRepository(parts.sceneStore)
    val history = data.history
    val thumbnails = ThumbnailStore(context, File(directory, "thumbnails"), io)
    val broadcasts = MadeBroadcasts(directory, parts.liveApi, parts.studio, scope, parts.clock::epochMs, io)
    val controller = LiveController(
        parts = parts,
        device = device,
        settingsStore = settings,
        scenes = scenes,
        keys = keys,
        history = history,
        broadcasts = broadcasts,
        fetchedRemote = remote.config,
        foreground = foreground,
        recordingDirectory = recordingDirectory,
        scope = scope,
    )

    val externalCamera = ExternalCamera(
        engine = parts.engine,
        network = network,
        clock = parts.clock,
        key = combine(settings.data, data.secrets.externalCameraKey, controller.remote, controller.inUse) { s, key, config, inUse ->
            key?.takeIf { s.externalCamera && inUse && config.isOn(Feature.EXTERNAL_CAMERA) }
        },
        scene = controller.shownScene,
        scope = scope,
    )

    val screenShare = ScreenShare(
        engine = parts.engine,
        capture = screenCapture,
        scenes = scenes,
        allowInForeground = foreground::allowScreen,
        live = controller.status.map { it.stage == Stage.LIVE },
        scene = controller.shownScene,
        scope = scope,
        switching = controller::switchSource,
    )

    val captions = Captions(
        engine = parts.engine,
        speech = speech,
        clock = parts.clock,
        scene = combine(controller.shownScene, controller.inUse) { scene, inUse -> scene.takeIf { inUse } },
        thermal = controller.status.map { it.quality?.thermalLevel ?: ThermalLevel.NORMAL }.distinctUntilChanged(),
        micLost = controller.status.map { EngineFailure.MICROPHONE in it.problems },
        show = controller::showCaption,
        scope = scope,
    )

    private val control = CompanionControl(
        controller = controller,
        scenes = scenes,
        unpin = { parts.chat?.unpin() },
        changeSettings = { change -> settings.updateData { change(it) } },
        scope = scope,
    )

    /** リモコンで操作される側（F-19）。 */
    val companion = CompanionDesk(
        network = network,
        clock = parts.clock,
        available = combine(controller.remote, controller.inUse) { config, inUse -> inUse && config.isOn(Feature.COMPANION) },
        status = companionStatus(),
        apply = control::apply,
        scope = scope,
        ports = companionPorts,
    )

    /** この端末をリモコンにする側（F-19）。 */
    val companionRemote = CompanionRemote(network, Build.MODEL, visible, scope)

    /** 変わったときと1秒ごとの様子。続けて変わっても、1秒に5回までにまとめる。 */
    private fun companionStatus() = combine(
        settings.data,
        merge(
            controller.status,
            scenes.collection,
            flow {
                while (true) {
                    emit(Unit)
                    delay(1_000)
                }
            },
        ),
    ) { settings, _ ->
        companionStatus(
            status = controller.status.value,
            scenes = scenes.collection.value,
            camera = controller.activeCamera(),
            settings = settings,
            batteryPercent = device.state.value.batteryPercent,
            commentPinned = parts.chat?.pinned?.value != null,
            encodedFps = parts.engine.stats.value.encodedFps,
            nowMs = parts.clock.monotonicMs(),
        )
    }.distinctUntilChanged().conflate().onEach { delay(200) }

    /** 同じ回線の機器とつなぐ許可がもらえた。 */
    fun onLocalNetworkAllowed() {
        externalCamera.onPermissionChanged()
        companion.onPermissionChanged()
    }

    fun start() {
        scope.launch {
            scenes.load()
            assets.load()
            settings.data.map { it.standbyImageId }.distinctUntilChanged().collect(data.studio::useStandbyImage)
        }
        scope.launch { moveCameraKey() }
        scope.launch {
            controller.forgetExpired()
            // ログアウトの途中で落ちていたら、消し終える。
            if ((auth == null || auth.state.value == AuthState.SIGNED_OUT) && history.hasAccountData()) controller.forgetAccount()
        }
        scope.launch { controller.remote.collect { parts.limitQuota(it.decision.quotaPerDevice) } }
        scope.launch {
            remote.loadSaved()
            // 同意の前には、通信しない。
            consent.await()
            while (true) {
                remote.refresh()
                // アプリを開いたままでも、次の配信には新しい設定を使う。
                delay(REFRESH_REMOTE_MS)
            }
        }
    }

    /** 外部カメラの合言葉を新しくする。残せなければ false。 */
    suspend fun renewCameraKey(): Boolean = withContext(io) { data.secrets.write(SecretStore.CAMERA_KEY, ExternalCamera.newKey()) }

    /** 前の版が設定の中に平文で書いた合言葉を、移してから消す。移せなければ、次に開いたときにやり直す。 */
    private suspend fun moveCameraKey() {
        withContext(io) { data.secrets.load() }
        val old = settings.data.first().externalCameraKey
        if (old.isEmpty()) return
        val moved = data.secrets.externalCameraKey.value != null || withContext(io) { data.secrets.write(SecretStore.CAMERA_KEY, old) }
        if (moved) settings.save { it.copy(externalCameraKey = "") }
    }

    /** この端末のデータを全部消す（仕様8章）。うまくいけばアプリが終わる。配信中は呼ばない。 */
    suspend fun eraseEverything(): Boolean {
        // Google の側の許可も外す。消したあとでは、外しに行けない。
        if (auth != null && auth.state.value != AuthState.SIGNED_OUT) auth.signOut()
        return eraseApp()
    }

    private companion object {
        const val REFRESH_REMOTE_MS = 60 * 60_000L
    }
}

/** 端末の試験は、[createGraph] だけを差し替えた子を使う（接続先と、カメラの代わりの絵）。 */
open class LiveCasterApp : Application() {
    private val created = lazy {
        createGraph().also {
            it.start()
            CleanUpService.schedule(this)
        }
    }
    val graph: AppGraph by created

    private val recordingDirectory by lazy { File(getExternalFilesDir(null) ?: filesDir, "recordings") }

    // 控えと機種変更の対象外の場所。
    private val data by lazy { LocalData(this, noBackupFilesDir, recordingDirectory, AndroidKeystoreKey("secrets")) }

    /** 期限の来た YouTube のデータを消す。画面を開いていなければ、映像の部品を作らず、通信もしない。 */
    suspend fun forgetExpired() {
        if (created.isInitialized()) return graph.controller.forgetExpired()
        data.history.tidy()
        val scope = CoroutineScope(currentCoroutineContext())
        MadeBroadcasts(noBackupFilesDir, live = null, studio = null, scope, System::currentTimeMillis).forgetExpired()
        val now = System.currentTimeMillis()
        SessionLogDirectory(File(noBackupFilesDir, "sessions")).forgetYouTube(now - HistoryStore.KEEP_YOUTUBE_MS, now + HistoryStore.CLOCK_SLACK_MS)
    }

    protected open fun createGraph(): AppGraph {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default.limitedParallelism(1) + safetyNet("LiveCaster"))
        val directory = noBackupFilesDir
        val auth = if (BuildConfig.GOOGLE_SIGN_IN) GoogleAuthSession(this, directory, data.secrets) else null
        val assets = AssetStore(this, File(filesDir, "assets"), data.studio)
        return AppGraph(
            context = this,
            parts = DefaultLiveParts(this, auth, assets, data.studio, directory, YOUTUBE_API_ORIGIN, apiKey = BuildConfig.YOUTUBE_API_KEY),
            device = AndroidDeviceMonitor(this),
            auth = auth,
            settings = DataStoreFactory.create(
                serializer = AppSettingsSerializer,
                corruptionHandler = ReplaceFileCorruptionHandler { AppSettings() },
                scope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
                produceFile = { File(directory, "settings.json") },
            ),
            keys = StreamKeyStore(File(directory, "stream-key"), AndroidKeystoreKey("stream-key")),
            assets = assets,
            data = data,
            remote = RemoteConfigRepository(
                url = BuildConfig.REMOTE_CONFIG_URL,
                directory = directory,
                context = RemoteContext(Platform.ANDROID, BuildConfig.VERSION_NAME, Build.MODEL, Build.VERSION.SDK_INT),
            ),
            feedback = FeedbackSender(BuildConfig.FEEDBACK_URL),
            foreground = ServiceForegroundHost(this),
            scope = scope,
            directory = directory,
            recordingDirectory = recordingDirectory,
        )
    }
}
