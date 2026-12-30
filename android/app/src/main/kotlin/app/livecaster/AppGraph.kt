package app.livecaster

import android.app.Application
import android.content.Context
import android.os.Build
import androidx.datastore.core.DataStore
import androidx.datastore.core.DataStoreFactory
import androidx.datastore.core.handlers.ReplaceFileCorruptionHandler
import app.livecaster.auth.GoogleAuthSession
import app.livecaster.auth.SignInSession
import app.livecaster.core.remote.Platform
import app.livecaster.core.remote.RemoteContext
import app.livecaster.device.AndroidDeviceMonitor
import app.livecaster.device.DeviceMonitor
import app.livecaster.feedback.FeedbackSender
import app.livecaster.live.DefaultLiveParts
import app.livecaster.live.ForegroundHost
import app.livecaster.live.LiveController
import app.livecaster.live.LiveParts
import app.livecaster.live.ServiceForegroundHost
import app.livecaster.remote.RemoteConfigRepository
import app.livecaster.scene.SceneRepository
import app.livecaster.store.AndroidKeystoreKey
import app.livecaster.store.AppSettings
import app.livecaster.store.AppSettingsSerializer
import app.livecaster.store.AssetStore
import app.livecaster.store.OpenSessionStore
import app.livecaster.store.RecapStore
import app.livecaster.store.StreamKeyStore
import java.io.File
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** アプリに1つだけ作るもの。試験では中身を差し替えて組み立てる。 */
class AppGraph(
    val context: Context,
    val parts: LiveParts,
    val device: DeviceMonitor,
    val auth: SignInSession?,
    val settings: DataStore<AppSettings>,
    val keys: StreamKeyStore,
    val assets: AssetStore,
    val remote: RemoteConfigRepository,
    val feedback: FeedbackSender,
    foreground: ForegroundHost,
    /** 1つのスレッドで順に動くもの。 */
    val scope: CoroutineScope,
    directory: File,
    val recordingDirectory: File,
    io: CoroutineDispatcher = Dispatchers.IO,
) {
    val scenes = SceneRepository(parts.sceneStore)
    val recaps = RecapStore(directory, io)
    val controller = LiveController(
        parts = parts,
        device = device,
        settingsStore = settings,
        scenes = scenes,
        keys = keys,
        openSessions = OpenSessionStore(directory, io),
        recaps = recaps,
        fetchedRemote = remote.config,
        foreground = foreground,
        recordingDirectory = recordingDirectory,
        scope = scope,
    )

    fun start() {
        scope.launch {
            scenes.load()
            assets.removeUnused(scenes.collection.value)
        }
        scope.launch { recaps.load() }
        scope.launch {
            remote.loadSaved()
            while (true) {
                remote.refresh()
                // アプリを開いたままでも、次の配信には新しい設定を使う。
                delay(REFRESH_REMOTE_MS)
            }
        }
    }

    private companion object {
        const val REFRESH_REMOTE_MS = 60 * 60_000L
    }
}

/** 端末の試験は、[createGraph] だけを差し替えた子を使う（接続先と、カメラの代わりの絵）。 */
open class LiveCasterApp : Application() {
    val graph: AppGraph by lazy { createGraph().also { it.start() } }

    protected open fun createGraph(): AppGraph {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default.limitedParallelism(1) + safetyNet("LiveCaster"))
        // 控えと機種変更の対象外の場所。
        val directory = noBackupFilesDir
        val auth = if (BuildConfig.GOOGLE_SIGN_IN) GoogleAuthSession(this, directory) else null
        val assets = AssetStore(this, File(filesDir, "assets"))
        return AppGraph(
            context = this,
            parts = DefaultLiveParts(this, auth, assets, directory),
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
            remote = RemoteConfigRepository(
                url = BuildConfig.REMOTE_CONFIG_URL,
                directory = directory,
                context = RemoteContext(Platform.ANDROID, BuildConfig.VERSION_NAME, Build.MODEL, Build.VERSION.SDK_INT),
            ),
            feedback = FeedbackSender(BuildConfig.FEEDBACK_URL),
            foreground = ServiceForegroundHost(this),
            scope = scope,
            directory = directory,
            recordingDirectory = File(getExternalFilesDir(null) ?: filesDir, "recordings"),
        )
    }
}
