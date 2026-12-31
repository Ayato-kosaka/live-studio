package app.livecaster.fake

import app.livecaster.core.Clock
import app.livecaster.core.LiveCasterJson
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatBatch
import app.livecaster.core.chat.ChatConnection
import app.livecaster.core.chat.ChatDisplay
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.chat.ChatHub
import app.livecaster.core.chat.ChatHubState
import app.livecaster.core.chat.EarlierSupport
import app.livecaster.core.control.NetworkInput
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.DefaultQualityController
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.core.metrics.MarkKind
import app.livecaster.core.metrics.MetricSample
import app.livecaster.core.metrics.SessionHeader
import app.livecaster.core.metrics.SessionLog
import app.livecaster.core.metrics.SessionMark
import app.livecaster.core.metrics.SessionSummary
import app.livecaster.core.profile.Personalizer
import app.livecaster.core.profile.ProfileStore
import app.livecaster.core.profile.SessionOutcome
import app.livecaster.core.profile.StartContext
import app.livecaster.core.profile.StartSuggestion
import app.livecaster.core.profile.StreamProfile
import app.livecaster.core.remote.RemoteDecision
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.scene.SceneStore
import app.livecaster.core.youtube.AdSchedule
import app.livecaster.core.youtube.AdStatus
import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.BroadcastStatus
import app.livecaster.core.youtube.IngestStatus
import app.livecaster.core.youtube.IngestStream
import app.livecaster.core.youtube.Latency
import app.livecaster.core.youtube.LiveApi
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.LiveStatistics
import app.livecaster.core.youtube.Moderator
import app.livecaster.core.youtube.MyChannel
import app.livecaster.core.youtube.NewBroadcast
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.PublicLive
import app.livecaster.core.youtube.Secret
import app.livecaster.core.youtube.StudioApi
import app.livecaster.core.youtube.ThumbnailImage
import app.livecaster.core.youtube.VideoCategory
import app.livecaster.live.LiveParts
import app.livecaster.live.PublicChat
import app.livecaster.live.SessionLogs
import app.livecaster.live.StreamDelay
import app.livecaster.stream.PublishFailure
import app.livecaster.stream.PublishState
import app.livecaster.stream.PublishStats
import app.livecaster.stream.PublishTarget
import app.livecaster.stream.ReconnectPolicy
import app.livecaster.stream.StreamPublisher
import java.io.IOException
import java.io.OutputStream
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.serialization.json.encodeToJsonElement

// 画面を作る・試すための仮の実装（試験だけ）。通信もカメラも使わない。

class FakeClock(var nowMs: Long = 1_000_000) : Clock {
    override fun monotonicMs() = nowMs

    override fun epochMs() = 1_798_000_000_000 + nowMs
}

class FakePublisher(private val clock: Clock) : StreamPublisher {
    override val state = MutableStateFlow<PublishState>(PublishState.Idle)
    override val stats = MutableStateFlow(PublishStats(NetworkInput(0, connected = false, queuedMs = 0, queuedBytes = 0, sentKbps = 0)))
    override val keyFrameRequests = MutableSharedFlow<Unit>(extraBufferCapacity = 1)

    /** 次につなぐときの結果。null ならつながる。 */
    var nextFailure: PublishFailure? = null

    /** これから何回続けて断るか。 */
    var refusals = 0

    /** つながらないまま、試し続ける。 */
    var neverConnect = false
    var target: PublishTarget? = null
        private set
    var networkChanges = 0
        private set

    override fun start(target: PublishTarget, policy: ReconnectPolicy) {
        check(state.value == PublishState.Idle || state.value is PublishState.Failed)
        this.target = target
        val failure = nextFailure
        nextFailure = null
        if (refusals > 0) {
            refusals--
            state.value = PublishState.Connecting
            state.value = PublishState.Failed(PublishFailure.REJECTED)
        } else if (neverConnect) lose() else if (failure == null) connected() else state.value = PublishState.Failed(failure)
    }

    fun connected(reconnects: Int = 0) {
        state.value = PublishState.Live(clock.monotonicMs(), reconnects)
        stats.value = PublishStats(NetworkInput(clock.monotonicMs(), connected = true, queuedMs = 40, queuedBytes = 30_000, sentKbps = 6_100))
    }

    fun lose() {
        val now = clock.monotonicMs()
        state.value = PublishState.Reconnecting(now, attempt = 1, nextAttemptAtMs = now + 1_000, cause = PublishFailure.NETWORK)
        stats.value = PublishStats(NetworkInput(now, connected = false, queuedMs = 0, queuedBytes = 0, sentKbps = 0))
    }

    override fun onNetworkChanged() {
        networkChanges++
    }

    override suspend fun stop() {
        state.value = PublishState.Idle
    }

    override fun onVideoFormat(format: VideoFormat) = Unit

    override fun onAudioFormat(format: AudioFormat) = Unit

    override fun onFrame(frame: EncodedFrame) = Unit

    override fun close() = Unit
}

class FakePersonalizer : Personalizer {
    /** 試験で返す提案。null なら利用者の設定のまま。 */
    var suggestion: StartSuggestion? = null

    override fun suggest(profile: StreamProfile, context: StartContext) = suggestion ?: StartSuggestion(QualityConfig(context.userTarget))

    override fun learn(profile: StreamProfile, outcome: SessionOutcome) =
        if (profile.enabled) profile.copy(outcomes = listOf(outcome) + profile.outcomes) else profile
}

class FakeProfileStore(var profile: StreamProfile = StreamProfile()) : ProfileStore {
    /** 端末の空きが無い。 */
    var full = false

    override suspend fun load() = profile

    override suspend fun save(profile: StreamProfile) {
        if (full) throw IOException("空きが無い")
        this.profile = profile
    }

    override suspend fun reset() {
        profile = StreamProfile(enabled = profile.enabled)
    }
}

class FakeSceneStore(var saved: SceneCollection? = null) : SceneStore {
    override suspend fun load() =
        saved ?: Scene(id = "default", name = "カメラだけ").let { SceneCollection(activeSceneId = it.id, scenes = listOf(it)) }

    override suspend fun save(collection: SceneCollection) {
        saved = collection
    }
}

class FakeSessionLog(override val header: SessionHeader) : SessionLog {
    val samples = mutableListOf<MetricSample>()
    val marks = mutableListOf<SessionMark>()
    override val isHealthy = true

    override fun append(sample: MetricSample) {
        samples += sample
    }

    override fun mark(mark: SessionMark) {
        marks += mark
    }

    override suspend fun summary() = SessionSummary(
        header = header,
        durationMs = maxOf(samples.lastOrNull()?.atMs ?: 0, marks.lastOrNull()?.atMs ?: 0),
        sampleCount = samples.size.toLong(),
        averageKbps = samples.map { it.sentKbps }.average().takeIf { !it.isNaN() }?.toInt() ?: 0,
        averageFps = samples.map { it.encodedFps }.average().takeIf { !it.isNaN() }?.toFloat() ?: 0f,
        disconnects = marks.count { it.kind == MarkKind.DISCONNECTED },
        disconnectedMs = samples.count { !it.connected } * 1_000L,
        droppedByEncoder = samples.lastOrNull()?.droppedByEncoder ?: 0,
        droppedByNetwork = samples.lastOrNull()?.droppedByNetwork ?: 0,
        maxBatteryC = samples.mapNotNull { it.batteryC }.maxOrNull(),
        peakViewers = samples.mapNotNull { it.viewers }.maxOrNull(),
        chatReceived = samples.lastOrNull()?.chatReceived ?: 0,
    )

    override suspend fun finish() = summary()

    override suspend fun export(out: OutputStream) {
        out.write(LiveCasterJson.encodeToJsonElement(SessionSummary.serializer(), summary()).toString().encodeToByteArray())
    }
}

class FakeSessionLogs : SessionLogs {
    val logs = mutableMapOf<String, FakeSessionLog>()

    override suspend fun create(header: SessionHeader) = FakeSessionLog(header).also { logs[header.sessionId] = it }

    override suspend fun summary(sessionId: String) = logs[sessionId]?.summary()

    override suspend fun export(sessionId: String, out: OutputStream) = (logs[sessionId] ?: throw IOException()).export(out)

    override suspend fun delete(sessionId: String) {
        logs.remove(sessionId)
    }

    /** 数を消すように頼まれた、いちばん新しい時刻。 */
    var forgottenBeforeEpochMs: Long? = null
        private set

    /** 数を消すように、番号で頼まれた回。 */
    val forgotten = mutableListOf<String>()

    override suspend fun forgetYouTube(startedBeforeEpochMs: Long, startedAfterEpochMs: Long) {
        forgottenBeforeEpochMs = startedBeforeEpochMs
    }

    override suspend fun forgetYouTube(sessionId: String) {
        forgotten += sessionId
    }
}

class FakeChatHub : ChatHub {
    override val state = MutableStateFlow(ChatHubState())
    override val display = MutableStateFlow(ChatDisplay())
    override val pinned = MutableStateFlow<ChatEvent?>(null)
    private val all = MutableSharedFlow<ChatBatch>(extraBufferCapacity = 64)

    override fun batches(subscriber: String): Flow<ChatBatch> = all

    /** いま読んでいるチャット。 */
    var reading: String? = null
        private set

    /** 読み始めるときに渡された、前の分。 */
    var earlier = EarlierSupport()
        private set

    override fun start(liveChatId: String, earlier: EarlierSupport) {
        reading = liveChatId
        this.earlier = earlier
        state.value = state.value.copy(connection = ChatConnection.LIVE)
    }

    override fun stop() {
        reading = null
        state.value = state.value.copy(connection = ChatConnection.STOPPED)
    }

    fun receive(vararg events: ChatEvent) {
        all.tryEmit(ChatBatch(events.toList()))
        display.value = display.value.copy(events = display.value.events + events)
        state.value = state.value.copy(received = state.value.received + events.size)
    }

    override fun pin(eventId: String): Boolean {
        pinned.value = display.value.events.firstOrNull { it.id == eventId } ?: return false
        return true
    }

    override fun unpin() {
        pinned.value = null
    }

    override fun removeLocally(eventId: String) {
        display.value = display.value.copy(events = display.value.events.filterNot { it.id == eventId })
        if (pinned.value?.id == eventId) pinned.value = null
    }

    override val hidden = MutableStateFlow<List<ChatAuthor>>(emptyList())

    override fun hideAuthor(author: ChatAuthor) {
        hidden.value = listOf(author) + hidden.value.filter { it.channelId != author.channelId }
        removeAuthorLocally(author.channelId)
    }

    override fun showAuthor(channelId: String) {
        hidden.value = hidden.value.filter { it.channelId != channelId }
    }

    override fun removeAuthorLocally(channelId: String) {
        display.value = display.value.copy(events = display.value.events.filterNot { it.authorChannelId == channelId })
        if (pinned.value?.authorChannelId == channelId) pinned.value = null
    }

    private val ChatEvent.authorChannelId: String?
        get() = when (this) {
            is ChatEvent.Text -> author.channelId
            is ChatEvent.Support -> author.channelId
            else -> null
        }
}

class FakeLiveApi : LiveApi {
    val broadcasts = mutableMapOf<String, Broadcast>()
    val sent = mutableListOf<String>()
    val banned = mutableListOf<Pair<String, Long?>>()
    val unbanned = mutableListOf<String>()
    val deleted = mutableListOf<String>()
    val created = mutableListOf<NewBroadcast>()

    /** 枠を作る直前に起きること。 */
    var beforeCreate: () -> Unit = {}

    /** 枠ができてから、返事が届くまでに起きること。 */
    var whileCreating: suspend () -> Unit = {}

    /** 次の要求を失敗させる。 */
    var nextError: LiveApiError? = null
    var viewers: Long? = null

    private fun failIfAsked() {
        nextError?.let {
            nextError = null
            throw LiveApiException(it)
        }
    }

    override suspend fun myChannel(): MyChannel {
        failIfAsked()
        return MyChannel("UC-test", "テストのチャンネル")
    }

    override suspend fun activeBroadcasts() = broadcasts.values.filter { it.status == BroadcastStatus.LIVE }

    override suspend fun upcomingBroadcasts() = broadcasts.values.filter { it.status == BroadcastStatus.READY }

    override suspend fun broadcast(id: String): Broadcast {
        failIfAsked()
        return broadcasts[id] ?: throw LiveApiException(LiveApiError.NOT_FOUND)
    }

    override suspend fun createBroadcast(request: NewBroadcast): Broadcast {
        beforeCreate()
        failIfAsked()
        created += request
        return put(
            Broadcast(
                id = "broadcast-${broadcasts.size + 1}",
                title = request.title,
                privacy = request.privacy,
                status = BroadcastStatus.READY,
                liveChatId = "chat-${broadcasts.size + 1}",
                scheduledStartMs = request.scheduledStartMs,
            ),
        ).also { whileCreating() }
    }

    override suspend fun updateBroadcast(id: String, title: String?, privacy: Privacy?): Broadcast {
        failIfAsked()
        return broadcast(id).let { put(it.copy(title = title ?: it.title, privacy = privacy ?: it.privacy)) }
    }

    override suspend fun disableAutoStop(id: String) = put(broadcast(id).copy(autoStop = false))

    override suspend fun reusableStream() = stream("stream-1")

    override suspend fun stream(id: String) = IngestStream(
        id = id,
        rtmpsUrl = PublishTarget.YOUTUBE_RTMPS,
        streamKey = Secret("fake-stream-key"),
        status = IngestStatus.ACTIVE,
    )

    override suspend fun bind(broadcastId: String, streamId: String) = put(broadcast(broadcastId).copy(boundStreamId = streamId))

    override suspend fun goLive(broadcastId: String) = put(broadcast(broadcastId).copy(status = BroadcastStatus.LIVE))

    override suspend fun complete(broadcastId: String): Broadcast {
        failIfAsked()
        return put(broadcast(broadcastId).copy(status = BroadcastStatus.COMPLETE))
    }

    override suspend fun concurrentViewers(broadcastId: String) = viewers

    override suspend fun sendChat(liveChatId: String, text: String) {
        failIfAsked()
        sent += text
    }

    override suspend fun deleteChat(messageId: String) {
        failIfAsked()
        deleted += messageId
    }

    override suspend fun ban(liveChatId: String, channelId: String, durationSec: Long?): String {
        failIfAsked()
        banned += channelId to durationSec
        return "ban-$channelId"
    }

    override suspend fun unban(banId: String) {
        failIfAsked()
        unbanned += banId
    }

    fun put(broadcast: Broadcast) = broadcast.also { broadcasts[it.id] = it }
}

/** 枠の設定・広告・管理者・数。[refused] に入れた操作は、いつも断る。 */
class FakeStudioApi(private val live: FakeLiveApi) : StudioApi {
    val calls = mutableListOf<String>()
    val refused = mutableMapOf<String, LiveApiError>()

    /** null なら、広告を使えないチャンネル。 */
    var ads: AdStatus? = null
    val moderators = mutableListOf<Moderator>()
    var likes: Long? = null

    private fun call(name: String, detail: String = "") {
        calls += if (detail.isEmpty()) name else "$name $detail"
        refused[name]?.let { throw LiveApiException(it) }
    }

    override suspend fun categories(region: String, language: String): List<VideoCategory> {
        call("categories")
        return listOf(VideoCategory("19", "旅行とイベント"), VideoCategory("20", "ゲーム"), VideoCategory("22", "ブログ"))
    }

    override suspend fun applyDetails(broadcastId: String, description: String, categoryId: String?) = call("details", "$categoryId")

    override suspend fun applyPlayback(broadcastId: String, latency: Latency, dvr: Boolean) = call("playback", "$latency $dvr")

    override suspend fun setThumbnail(broadcastId: String, image: ThumbnailImage) = call("thumbnail", "${image.bytes.size}")

    override suspend fun deleteBroadcast(broadcastId: String) {
        call("delete", broadcastId)
        live.broadcasts.remove(broadcastId)
    }

    override suspend fun ads(broadcastId: String): AdStatus? {
        call("ads")
        return ads
    }

    override suspend fun insertAd(broadcastId: String) = call("insertAd")

    override suspend fun setAdSchedule(broadcastId: String, schedule: AdSchedule): AdStatus {
        call("schedule", "$schedule")
        return AdStatus(on = true, schedule = schedule).also { ads = it }
    }

    override suspend fun moderators(liveChatId: String): List<Moderator> {
        call("moderators")
        return moderators.toList()
    }

    override suspend fun addModerator(liveChatId: String, channelId: String): Moderator {
        call("appoint", channelId)
        return Moderator("moderator-$channelId", channelId, "視聴者").also { moderators += it }
    }

    override suspend fun removeModerator(moderatorId: String) {
        call("dismiss", moderatorId)
        moderators.removeAll { it.id == moderatorId }
    }

    override suspend fun statistics(broadcastId: String): LiveStatistics {
        call("statistics")
        return LiveStatistics(live.viewers, likes)
    }

    override suspend fun pastBroadcasts(): List<Broadcast> {
        call("past")
        return live.broadcasts.values.filter { it.status == BroadcastStatus.COMPLETE }
    }
}

/** ログインなしのコメント。[lives] にある配信だけが見つかる。 */
class FakePublicChat : PublicChat {
    val lives = mutableMapOf<String, PublicLive>()
    var isUsed = false
        private set

    override suspend fun find(urlOrId: String): PublicLive = lives[urlOrId] ?: throw LiveApiException(LiveApiError.NOT_FOUND)

    override fun use(on: Boolean) {
        isUsed = on
    }
}

class FakeLiveParts(
    override val clock: Clock,
    scope: CoroutineScope,
    override val liveApi: FakeLiveApi? = null,
    override val engine: FakeEngine = FakeEngine(clock, scope),
    override val publicChat: FakePublicChat? = null,
) : LiveParts {
    override val studio: FakeStudioApi? = liveApi?.let(::FakeStudioApi)
    val personalizer = FakePersonalizer()
    override val profileStore = FakeProfileStore()
    override val sceneStore = FakeSceneStore()
    override val sessionLogs = FakeSessionLogs()
    override val chat: FakeChatHub? = if (liveApi != null || publicChat != null) FakeChatHub() else null

    /** 最後に作った送信。 */
    var publisher: FakePublisher? = null
        private set
    var nextPublishFailure: PublishFailure? = null
    var neverConnect = false

    override fun takeChatLagMs(): Long? = null

    override fun personalizer(decision: RemoteDecision) = personalizer

    /** 最後に渡した送信。遅らせるときは、[publisher] を包んだほう。 */
    var latest: StreamPublisher? = null
        private set

    /** 遅らせるほうの部品が使うスレッド。 */
    var delayDispatcher: CoroutineDispatcher = Dispatchers.Main

    override fun newPublisher(delayMs: Long): StreamPublisher {
        val made = FakePublisher(clock).also {
            it.nextFailure = nextPublishFailure
            it.neverConnect = neverConnect
            nextPublishFailure = null
            publisher = it
        }
        return StreamDelay.wrap(made, clock, delayMs, delayDispatcher).also { latest = it }
    }

    override fun newQualityController(config: QualityConfig) = DefaultQualityController(config)
}
