package app.livecaster.live

import android.content.Context
import android.os.SystemClock
import app.livecaster.core.Clock
import app.livecaster.core.chat.ChatHub
import app.livecaster.core.chat.ChatSource
import app.livecaster.core.chat.DefaultChatHub
import app.livecaster.core.chat.YouTubeChatSource
import app.livecaster.core.control.DefaultQualityController
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.metrics.SessionHeader
import app.livecaster.core.metrics.SessionLog
import app.livecaster.core.metrics.SessionLogDirectory
import app.livecaster.core.metrics.SessionSummary
import app.livecaster.core.profile.DefaultPersonalizer
import app.livecaster.core.profile.FileProfileStore
import app.livecaster.core.profile.Personalizer
import app.livecaster.core.remote.RemoteDecision
import app.livecaster.core.scene.FileSceneStore
import app.livecaster.core.youtube.ApiCredential
import app.livecaster.core.youtube.AuthSession
import app.livecaster.core.youtube.DailyQuotaLedger
import app.livecaster.core.youtube.FileQuotaStore
import app.livecaster.core.youtube.LiveApi
import app.livecaster.core.youtube.OkHttpTransport
import app.livecaster.core.youtube.YOUTUBE_API_ORIGIN
import app.livecaster.core.youtube.YouTubeLiveApi
import app.livecaster.media.DefaultLiveEngine
import app.livecaster.media.input.DeviceInputs
import app.livecaster.media.input.MediaInputs
import app.livecaster.safetyNet
import app.livecaster.store.AssetStore
import app.livecaster.stream.RtmpStreamPublisher
import app.livecaster.stream.StreamPublisher
import java.io.File
import java.io.IOException
import java.io.OutputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob

/** 端末のカメラ・マイクと、本物の YouTube につなぐ部品。アプリに1つだけ作る。 */
class DefaultLiveParts(
    context: Context,
    auth: AuthSession?,
    assets: AssetStore,
    /** 控えと機種変更の対象外の場所。 */
    directory: File,
    /** 試験では擬似 YouTube に替える。 */
    youtubeOrigin: String = YOUTUBE_API_ORIGIN,
    /** 試験では、カメラとマイクの代わりに生成した絵と音に替える。 */
    inputs: MediaInputs = DeviceInputs(context),
    override val clock: Clock = DeviceClock,
) : LiveParts {
    /** コメントの整理と記録の書き込み。配信の進行（1つのスレッド）を待たせないように分ける。 */
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default + safetyNet("LiveCaster"))

    override val engine = DefaultLiveEngine(context, assets::file, inputs)
    override val profileStore = FileProfileStore(File(directory, "profile.json"))
    override val sceneStore = FileSceneStore(File(directory, "scenes.json"))
    override val sessionLogs: SessionLogs = StoredSessionLogs(SessionLogDirectory(File(directory, "sessions")), scope)

    override val liveApi: LiveApi?
    private val chatHub: DefaultChatHub?
    override val chat: ChatHub? get() = chatHub

    init {
        if (auth == null) {
            liveApi = null
            chatHub = null
        } else {
            val transport = OkHttpTransport()
            val quota = DailyQuotaLedger(clock, FileQuotaStore(File(directory, "quota.json")))
            val user = ApiCredential.User(auth)
            liveApi = YouTubeLiveApi(transport, auth, quota, clock, youtubeOrigin)
            chatHub = DefaultChatHub(
                scope = scope,
                clock = clock,
                quota = quota,
                stream = YouTubeChatSource(ChatSource.Kind.STREAM, transport, user, clock, youtubeOrigin),
                poll = YouTubeChatSource(ChatSource.Kind.POLL, transport, user, clock, youtubeOrigin),
            )
        }
    }

    override fun takeChatLagMs(): Long? = chatHub?.takeMaxDeliveryLagMs()

    override fun personalizer(decision: RemoteDecision): Personalizer = DefaultPersonalizer(decision.thermal, decision.widgetFps)

    override fun newPublisher(delayMs: Long): StreamPublisher = StreamDelay.wrap(RtmpStreamPublisher(clock), clock, delayMs)

    override fun newQualityController(config: QualityConfig) = DefaultQualityController(config)
}

private class StoredSessionLogs(private val directory: SessionLogDirectory, private val scope: CoroutineScope) : SessionLogs {
    override suspend fun create(header: SessionHeader): SessionLog {
        try {
            directory.prune()
        } catch (_: IOException) {
            // 片づけられなくても、配信は始める。
        }
        return directory.create(header, scope)
    }

    override suspend fun summary(sessionId: String): SessionSummary? = try {
        directory.summary(sessionId)
    } catch (_: IOException) {
        null
    }

    override suspend fun export(sessionId: String, out: OutputStream) = directory.export(sessionId, out)

    override suspend fun delete(sessionId: String) = directory.delete(sessionId)
}

private object DeviceClock : Clock {
    /** 端末が眠っているあいだも進む時計。 */
    override fun monotonicMs() = SystemClock.elapsedRealtime()

    override fun epochMs() = System.currentTimeMillis()
}
