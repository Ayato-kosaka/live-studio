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
import app.livecaster.core.scene.SceneStore
import app.livecaster.core.youtube.ApiCredential
import app.livecaster.core.youtube.AuthSession
import app.livecaster.core.youtube.DailyQuotaLedger
import app.livecaster.core.youtube.FileQuotaStore
import app.livecaster.core.youtube.LiveApi
import app.livecaster.core.youtube.OkHttpTransport
import app.livecaster.core.youtube.PublicLiveLookup
import app.livecaster.core.youtube.Secret
import app.livecaster.core.youtube.StudioApi
import app.livecaster.core.youtube.YouTubeLiveApi
import app.livecaster.core.youtube.YouTubeStudioApi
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
    override val sceneStore: SceneStore,
    /** 控えと機種変更の対象外の場所。 */
    directory: File,
    /** YouTube の API の宛先。試験では擬似 YouTube に替える。書き忘れた試験が本物へ要求を送らないように、既定の値は持たせない。 */
    youtubeOrigin: String,
    /** 試験では、カメラとマイクの代わりに生成した絵と音に替える。 */
    inputs: MediaInputs = DeviceInputs(context),
    override val clock: Clock = DeviceClock,
    /** ログインなしで公開の配信を読むための API キー（F-35）。空なら、その機能を出さない。 */
    apiKey: String = "",
) : LiveParts {
    /** コメントの整理と記録の書き込み。配信の進行（1つのスレッド）を待たせないように分ける。 */
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default + safetyNet("LiveCaster"))

    override val engine = DefaultLiveEngine(context, assets::file, inputs)
    override val profileStore = FileProfileStore(File(directory, "profile.json"))
    override val sessionLogs: SessionLogs = StoredSessionLogs(SessionLogDirectory(File(directory, "sessions")), scope)

    override val liveApi: LiveApi?
    override val studio: StudioApi?
    override val publicChat: KeyedPublicChat?
    private val chatHub: DefaultChatHub?
    private val quota = DailyQuotaLedger(clock, FileQuotaStore(File(directory, "quota.json")))
    override val chat: ChatHub? get() = chatHub

    init {
        val user = auth?.let(ApiCredential::User)
        val key = apiKey.takeIf(String::isNotBlank)?.let { ApiCredential.Key(Secret(it), appSignatureHeaders(context)) }
        if (user == null && key == null) {
            liveApi = null
            studio = null
            publicChat = null
            chatHub = null
        } else {
            val transport = OkHttpTransport()
            liveApi = auth?.let { YouTubeLiveApi(transport, it, quota, clock, youtubeOrigin) }
            studio = auth?.let { YouTubeStudioApi(transport, it, quota, youtubeOrigin) }
            val public = key?.let { KeyedPublicChat(PublicLiveLookup(transport, it, quota, youtubeOrigin)) }
            publicChat = public
            fun source(kind: ChatSource.Kind): ChatSource {
                fun from(credential: ApiCredential?) = credential?.let { YouTubeChatSource(kind, transport, it, clock, youtubeOrigin) }
                return SwitchingChatSource(kind, from(user), from(key)) { public?.isUsed == true }
            }
            chatHub = DefaultChatHub(
                scope = scope,
                clock = clock,
                quota = quota,
                stream = source(ChatSource.Kind.STREAM),
                poll = source(ChatSource.Kind.POLL),
            )
        }
    }

    override fun limitQuota(units: Int) {
        quota.dailyLimit = units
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

    override suspend fun forgetYouTube(startedBeforeEpochMs: Long, startedAfterEpochMs: Long) = directory.forgetYouTube(startedBeforeEpochMs, startedAfterEpochMs)

    override suspend fun forgetYouTube(sessionId: String) = directory.forgetYouTube(sessionId)
}

private object DeviceClock : Clock {
    /** 端末が眠っているあいだも進む時計。 */
    override fun monotonicMs() = SystemClock.elapsedRealtime()

    override fun epochMs() = System.currentTimeMillis()
}
