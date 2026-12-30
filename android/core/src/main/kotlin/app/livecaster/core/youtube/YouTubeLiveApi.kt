package app.livecaster.core.youtube

import app.livecaster.core.Clock
import kotlinx.coroutines.delay
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject

/**
 * YouTube Data API v3 による [LiveApi]。
 * 欄と条件の出所: https://developers.google.com/youtube/v3/live/docs （2026-12-30 確認）
 */
class YouTubeLiveApi(
    transport: HttpTransport,
    session: AuthSession,
    quota: QuotaLedger,
    private val clock: Clock,
    origin: String = YOUTUBE_API_ORIGIN,
    /**
     * このアプリの入口に付ける名前。YouTube Studio で利用者にも見える。これで見分けて使い回すので、
     * **両 OS で同じ文字にし、一度公開したら変えない**（変えると新しい鍵ができ、別の端末から続けられなくなる）。
     */
    private val streamTitle: String = "スマートフォン配信",
) : LiveApi {
    private val http = YouTubeHttp(transport, ApiCredential.User(session), quota, origin)

    override suspend fun myChannel(): MyChannel {
        val item = http.get(ApiMethod.CHANNELS_LIST, "channels", "part" to "id,snippet", "mine" to "true")
            .items().firstOrNull() ?: throw LiveApiException(LiveApiError.NOT_FOUND, "channelNotFound")
        val snippet = item.child("snippet")
        return MyChannel(
            id = item.text("id") ?: throw YouTubeHttp.malformed(),
            title = snippet.text("title").orEmpty(),
            avatarUrl = snippet.child("thumbnails").child("default").text("url"),
        )
    }

    override suspend fun activeBroadcasts(): List<Broadcast> = broadcasts("active")

    override suspend fun upcomingBroadcasts(): List<Broadcast> = broadcasts("upcoming")

    private suspend fun broadcasts(status: String): List<Broadcast> =
        pages(ApiMethod.BROADCASTS_LIST, "liveBroadcasts", "part" to BROADCAST_PARTS, "broadcastStatus" to status)
            .map { it.toBroadcast() }

    override suspend fun broadcast(id: String): Broadcast = rawBroadcast(id).toBroadcast()

    private suspend fun rawBroadcast(id: String): JsonObject =
        http.get(ApiMethod.BROADCASTS_LIST, "liveBroadcasts", "part" to BROADCAST_PARTS, "id" to id)
            .items().firstOrNull() ?: throw LiveApiException(LiveApiError.NOT_FOUND, "liveBroadcastNotFound")

    override suspend fun createBroadcast(request: NewBroadcast): Broadcast {
        // 予定時刻は未来でないと断られる。端末の時計の少しの遅れも見込む。映像が届けば、この時刻を待たずに始まる。
        val scheduled = formatTime(request.scheduledStartMs ?: (clock.epochMs() + START_MARGIN_MS))
        val body = buildJsonObject {
            putJsonObject("snippet") {
                put("title", request.title)
                put("description", request.description)
                put("scheduledStartTime", scheduled)
            }
            putJsonObject("status") {
                put("privacyStatus", request.privacy.apiName)
                put("selfDeclaredMadeForKids", request.madeForKids)
            }
            putJsonObject("contentDetails") {
                put("enableAutoStart", true)
                put("enableAutoStop", false)
                // 既定の true のままだと、先に「テスト中」へ移さないと始められない。
                putJsonObject("monitorStream") { put("enableMonitorStream", false) }
            }
        }
        return try {
            http.write(
                ApiMethod.BROADCASTS_INSERT, HttpMethod.POST, "liveBroadcasts", body, "part" to BROADCAST_PARTS,
            ).toBroadcast()
        } catch (e: LiveApiException) {
            // 応答だけが失われて、枠はできていることがある。題と予定時刻が同じ枠があれば、それを使う。
            if (e.error != LiveApiError.TRANSIENT) throw e
            val made = runCatchingApi { upcomingBroadcasts() }.orEmpty()
            made.firstOrNull { it.title == request.title && it.scheduledStartMs == parseTime(scheduled) } ?: throw e
        }
    }

    override suspend fun updateBroadcast(id: String, title: String?, privacy: Privacy?): Broadcast {
        require(title == null || (title.isNotBlank() && title.length <= 100)) { "題は1〜100字" }
        val current = rawBroadcast(id)
        if (title == null && privacy == null) return current.toBroadcast()
        val snippet = current.child("snippet")
        return update(
            current,
            if (title == null) null else buildJsonObject {
                put("title", title)
                copy(snippet, "description", "categoryId", "scheduledStartTime", "scheduledEndTime")
            },
            if (privacy == null) null else buildJsonObject { put("privacyStatus", privacy.apiName) },
            null,
        )
    }

    override suspend fun disableAutoStop(id: String): Broadcast {
        val current = rawBroadcast(id)
        val details = current.child("contentDetails")
        if (!details.flag("enableAutoStop")) return current.toBroadcast()
        val monitor = details.child("monitorStream")
        return update(
            current, null, null,
            buildJsonObject {
                put("enableAutoStop", false)
                putJsonObject("monitorStream") {
                    put("enableMonitorStream", monitor.flag("enableMonitorStream"))
                    if (monitor.flag("enableMonitorStream")) {
                        put("broadcastStreamDelayMs", monitor.text("broadcastStreamDelayMs")?.toLongOrNull() ?: 0L)
                    }
                }
                // 書かないと、字幕を使っている枠では断られ、360度の枠では設定が外れる。
                if ("closedCaptionsType" in details) copy(details, "closedCaptionsType") else copy(details, "enableClosedCaptions")
                if (details.text("projection") == "360") copy(details, "projection")
            },
        )
    }

    /** null の部分は送らない。応答には送った部分しか入らないので、残りは直前に読んだ値で補う。 */
    private suspend fun update(current: JsonObject, snippet: JsonObject?, status: JsonObject?, details: JsonObject?): Broadcast {
        val changes = listOf("snippet" to snippet, "status" to status, "contentDetails" to details)
            .mapNotNull { (name, value) -> value?.let { name to it } }.toMap()
        val reply = http.write(
            ApiMethod.BROADCASTS_UPDATE,
            HttpMethod.PUT,
            "liveBroadcasts",
            JsonObject(mapOf("id" to current.getValue("id")) + changes),
            "part" to (listOf("id") + changes.keys).joinToString(","),
        )
        return JsonObject(current + reply).toBroadcast()
    }

    override suspend fun reusableStream(): IngestStream {
        findStream()?.let { return it }
        val body = buildJsonObject {
            putJsonObject("snippet") { put("title", streamTitle) }
            putJsonObject("cdn") {
                put("ingestionType", "rtmp")
                // 熱と回線に合わせて途中で画質を変えるので、固定しない。作った後は変えられない。
                put("resolution", "variable")
                put("frameRate", "variable")
            }
            putJsonObject("contentDetails") { put("isReusable", true) }
        }
        return try {
            http.write(ApiMethod.STREAMS_INSERT, HttpMethod.POST, "liveStreams", body, "part" to STREAM_PARTS)
                .toIngestStream()
        } catch (e: LiveApiException) {
            if (e.error != LiveApiError.TRANSIENT) throw e
            runCatchingApi { findStream() } ?: throw e
        }
    }

    /** 同じ名前が2つあっても、どの端末でも同じものを選ぶように、いちばん古いものにする。 */
    private suspend fun findStream(): IngestStream? =
        pages(ApiMethod.STREAMS_LIST, "liveStreams", "part" to STREAM_PARTS, "mine" to "true")
            .filter {
                val cdn = it.child("cdn")
                it.child("snippet").text("title") == streamTitle &&
                    cdn.text("ingestionType") == "rtmp" && cdn.text("resolution") == "variable"
            }
            .minWithOrNull(compareBy({ it.child("snippet").time("publishedAt") ?: Long.MAX_VALUE }, { it.text("id") }))
            ?.toIngestStream()

    override suspend fun stream(id: String): IngestStream =
        http.get(ApiMethod.STREAMS_LIST, "liveStreams", "part" to STREAM_PARTS, "id" to id)
            .items().firstOrNull()?.toIngestStream() ?: throw LiveApiException(LiveApiError.NOT_FOUND, "liveStreamNotFound")

    override suspend fun bind(broadcastId: String, streamId: String): Broadcast = http.write(
        ApiMethod.BROADCASTS_BIND, HttpMethod.POST, "liveBroadcasts/bind", null,
        "id" to broadcastId, "streamId" to streamId, "part" to BROADCAST_PARTS,
    ).toBroadcast()

    override suspend fun goLive(broadcastId: String): Broadcast {
        val raw = rawBroadcast(broadcastId)
        val now = raw.toBroadcast()
        if (now.status in STARTED) return now
        // Studio で作った枠は、先に「テスト中」を通らないと始められないことがある。
        val needsTesting = raw.child("contentDetails").child("monitorStream").flag("enableMonitorStream")
        if (needsTesting && now.status in setOf(BroadcastStatus.CREATED, BroadcastStatus.READY, BroadcastStatus.TEST_STARTING)) {
            if (now.status != BroadcastStatus.TEST_STARTING) {
                val moved = transition(broadcastId, "testing", STARTED + BroadcastStatus.TESTING + BroadcastStatus.TEST_STARTING)
                if (moved.status in STARTED) return moved
            }
            awaitTesting(broadcastId)
        }
        return transition(broadcastId, "live", STARTED)
    }

    /** 「テスト中」になるまでは、公式の案内で通常5〜10秒、長くて1分。 */
    private suspend fun awaitTesting(broadcastId: String) {
        val deadline = clock.monotonicMs() + TESTING_LIMIT_MS
        while (broadcast(broadcastId).status == BroadcastStatus.TEST_STARTING) {
            if (clock.monotonicMs() >= deadline) throw LiveApiException(LiveApiError.TRANSIENT, "testStarting")
            delay(TESTING_POLL_MS)
        }
    }

    override suspend fun complete(broadcastId: String): Broadcast {
        val now = broadcast(broadcastId)
        if (now.status == BroadcastStatus.COMPLETE) return now
        return transition(broadcastId, "complete", setOf(BroadcastStatus.COMPLETE))
    }

    /**
     * 状態を移す。失敗しても、読み直して [done] になっていれば成功とする。
     * 応答だけが失われたときと、自動開始と重なって「もう移っている」と断られたときに、失敗と見せないため。
     */
    private suspend fun transition(id: String, to: String, done: Set<BroadcastStatus>): Broadcast = try {
        http.write(
            ApiMethod.BROADCASTS_TRANSITION, HttpMethod.POST, "liveBroadcasts/transition", null,
            "id" to id, "broadcastStatus" to to, "part" to BROADCAST_PARTS,
        ).toBroadcast()
    } catch (e: LiveApiException) {
        if (e.error != LiveApiError.TRANSIENT && e.error != LiveApiError.INVALID_TRANSITION) throw e
        runCatchingApi { broadcast(id) }?.takeIf { it.status in done } ?: throw e
    }

    override suspend fun concurrentViewers(broadcastId: String): Long? =
        http.get(ApiMethod.VIDEOS_LIST, "videos", "part" to "liveStreamingDetails", "id" to broadcastId)
            .items().firstOrNull()?.child("liveStreamingDetails")?.text("concurrentViewers")?.toLongOrNull()

    override suspend fun sendChat(liveChatId: String, text: String) {
        require(text.isNotBlank()) { "空のコメントは送れない" }
        val body = buildJsonObject {
            putJsonObject("snippet") {
                put("liveChatId", liveChatId)
                put("type", "textMessageEvent")
                putJsonObject("textMessageDetails") { put("messageText", text) }
            }
        }
        http.write(ApiMethod.CHAT_INSERT, HttpMethod.POST, "liveChat/messages", body, "part" to "snippet")
    }

    override suspend fun deleteChat(messageId: String) {
        http.write(ApiMethod.CHAT_DELETE, HttpMethod.DELETE, "liveChat/messages", null, "id" to messageId)
    }

    override suspend fun ban(liveChatId: String, channelId: String, durationSec: Long?): String {
        require(durationSec == null || durationSec in 1..86_400) { "一時停止は1〜86,400秒" }
        val body = buildJsonObject {
            putJsonObject("snippet") {
                put("liveChatId", liveChatId)
                put("type", if (durationSec == null) "permanent" else "temporary")
                if (durationSec != null) put("banDurationSeconds", durationSec.toString())
                putJsonObject("bannedUserDetails") { put("channelId", channelId) }
            }
        }
        return http.write(ApiMethod.CHAT_BAN_INSERT, HttpMethod.POST, "liveChat/bans", body, "part" to "snippet")
            .text("id") ?: throw YouTubeHttp.malformed()
    }

    override suspend fun unban(banId: String) {
        http.write(ApiMethod.CHAT_BAN_DELETE, HttpMethod.DELETE, "liveChat/bans", null, "id" to banId)
    }

    /** 全ページを読む。取り消し忘れの予約が大量にあっても割り当てを食いつぶさないように、上限を置く。 */
    private suspend fun pages(method: ApiMethod, path: String, vararg query: Pair<String, String?>): List<JsonObject> {
        val all = ArrayList<JsonObject>()
        var token: String? = null
        repeat(MAX_PAGES) {
            val page = http.get(method, path, *query, "maxResults" to "50", "pageToken" to token)
            all += page.items()
            token = page.text("nextPageToken") ?: return all
        }
        return all
    }

    private suspend fun <T> runCatchingApi(block: suspend () -> T): T? = try {
        block()
    } catch (_: LiveApiException) {
        null
    }

    private fun JsonObjectBuilder.copy(from: JsonObject, vararg names: String) {
        for (name in names) from[name]?.let { put(name, it) }
    }

    private companion object {
        const val BROADCAST_PARTS = "id,snippet,status,contentDetails"
        const val STREAM_PARTS = "id,snippet,cdn,status,contentDetails"
        const val START_MARGIN_MS = 30_000L
        const val TESTING_POLL_MS = 2_000L
        const val TESTING_LIMIT_MS = 60_000L
        const val MAX_PAGES = 5
        val STARTED = setOf(BroadcastStatus.LIVE, BroadcastStatus.LIVE_STARTING)
    }
}
