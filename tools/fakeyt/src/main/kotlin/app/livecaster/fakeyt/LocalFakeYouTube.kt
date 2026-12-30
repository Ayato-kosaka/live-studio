package app.livecaster.fakeyt

import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.youtube.ApiMethod
import app.livecaster.core.youtube.IngestHealth
import app.livecaster.core.youtube.IngestStatus
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
import java.time.Instant
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/** [FakeYouTube] の実装。JVM でも Android の端末の中でも動く。 */
class LocalFakeYouTube(private val options: FakeOptions = FakeOptions()) : FakeYouTube {
    private class Refusal(val status: Int, val reason: String) : Exception(reason)

    private class Rule(var left: Int, val pathContains: String?, val fault: Fault?, val delayMs: Long)

    private val server = MiniHttpServer(::handle)
    private val lock = Any()
    private val broadcasts = LinkedHashMap<String, JsonObject>()
    private val streams = LinkedHashMap<String, JsonObject>()
    private val rooms = ConcurrentHashMap<String, ChatRoom>()
    private val bans = HashMap<String, String>()

    /** 管理者の ID とチャンネル。本物と同じく、そのチャンネルの全部の配信に効く。 */
    private val moderators = LinkedHashMap<String, String>()
    private val statistics = HashMap<String, Pair<Long?, Long?>>()
    private val images = HashMap<String, ByteArray>()
    private val cuepoints = ArrayList<String>()
    private val rules = ArrayList<Rule>()
    private val lastListAtMs = ConcurrentHashMap<String, Long>()
    private val streaming = ConcurrentHashMap.newKeySet<Exchange>()
    private val units = AtomicInteger()
    private val serial = AtomicInteger()

    override val baseUrl: String get() = "http://127.0.0.1:${server.port}"
    override val streamSeconds: Int get() = options.streamSeconds
    override val unitsUsed: Int get() = units.get()

    @Volatile override var validAccessToken: String = "access-1"
        private set
    override val validApiKey: String = "fake-api-key"
    override val validRefreshToken: String = "refresh-1"

    override fun start() = server.start(options.port)

    override fun close() = server.close()

    override fun addLiveBroadcast(id: String, title: String): String = synchronized(lock) {
        putBroadcast(
            id,
            snippet = buildJsonObject {
                put("title", title)
                put("description", "")
                put("scheduledStartTime", now())
                put("actualStartTime", now())
            },
            status = buildJsonObject {
                put("privacyStatus", "public")
                put("lifeCycleStatus", "live")
            },
            details = buildJsonObject {
                put("enableAutoStart", true)
                put("enableAutoStop", false)
                putJsonObject("monitorStream") { put("enableMonitorStream", false) }
            },
        )
        chatId(id)
    }

    override fun setIngest(streamId: String, status: IngestStatus, health: IngestHealth) = synchronized(lock) {
        val stream = streams.getValue(streamId)
        streams[streamId] = stream + ("status" to buildJsonObject {
            put("streamStatus", status.name.lowercase())
            putJsonObject("healthStatus") {
                put("status", if (health == IngestHealth.NO_DATA || status != IngestStatus.ACTIVE) "noData" else health.name.lowercase())
            }
        })
        for ((id, broadcast) in broadcasts.toList()) {
            val details = broadcast.child("contentDetails")
            if (details.text("boundStreamId") != streamId) continue
            val state = broadcast.child("status").text("lifeCycleStatus")
            if (status == IngestStatus.ACTIVE && details.flag("enableAutoStart") && state == "ready") move(id, "live")
            // 本物は約1分後。試験を待たせないように、すぐ終える。
            if (status == IngestStatus.INACTIVE && details.flag("enableAutoStop") && state == "live") move(id, "complete")
        }
    }

    /** 配信キーから入口を引く。知らないキーなら null。 */
    fun streamIdOf(key: String): String? = synchronized(lock) { key.removePrefix(KEY_PREFIX).takeIf { it != key && it in streams } }

    /** 配信枠の ID と、いまの状態（本物の `lifeCycleStatus`）。作った順。 */
    fun lifeCycles(): Map<String, String> = synchronized(lock) {
        broadcasts.mapValues { it.value.child("status").text("lifeCycleStatus").orEmpty() }
    }

    fun chatOf(broadcastId: String): String = chatId(broadcastId)

    override fun post(liveChatId: String, events: List<ChatEvent>) =
        checkNotNull(rooms[liveChatId]) { "$liveChatId は無い" }.post(events)

    override fun failNext(fault: Fault, times: Int, pathContains: String?) = addRule(Rule(times, pathContains, fault, 0))

    override fun delayNext(delayMs: Long, times: Int, pathContains: String?) = addRule(Rule(times, pathContains, null, delayMs))

    private fun addRule(rule: Rule) {
        synchronized(rules) { rules += rule }
    }

    override fun dropConnections() = streaming.toList().forEach { it.abort() }

    override fun expireAccessToken() {
        validAccessToken = "expired-${serial.incrementAndGet()}"
    }

    /** 同時視聴者数と高評価。null なら、本物と同じく欄ごと返さない（隠している・分からない）。 */
    fun setStatistics(broadcastId: String, viewers: Long?, likes: Long?): Unit = synchronized(lock) {
        statistics[broadcastId] = viewers to likes
    }

    /** 枠の中身そのまま。無ければ null。 */
    fun broadcastJson(id: String): JsonObject? = synchronized(lock) { broadcasts[id] }

    /** 届いたサムネイル。 */
    fun thumbnailOf(broadcastId: String): ByteArray? = synchronized(lock) { images[broadcastId] }

    /** 広告を入れられた枠の ID。入れた順。 */
    fun adsInserted(): List<String> = synchronized(lock) { cuepoints.toList() }

    /** 管理者のチャンネル。任命した順。 */
    fun moderatorChannels(): List<String> = synchronized(lock) { moderators.values.toList() }

    // ---- 要求の受け付け ----

    private fun handle(exchange: Exchange) {
        val rule = synchronized(rules) {
            rules.firstOrNull { it.pathContains == null || it.pathContains in exchange.path }
                ?.also { if (--it.left == 0) rules -= it }
        }
        val path = exchange.path.removePrefix("/upload").removePrefix("/youtube/v3/")
        val route = "${exchange.method} $path"
        METHODS[route]?.let { units.addAndGet(it.units) }
        if (rule != null && rule.delayMs > 0) Thread.sleep(rule.delayMs)
        try {
            when (rule?.fault) {
                null -> answer(exchange, route)
                Fault.LOST_REPLY -> {
                    if (METHODS[route] != null) authorize(exchange, route)
                    reply(exchange, route)
                    exchange.abort()
                }
                else -> throw Refusal(rule.fault.httpStatus, rule.fault.reason)
            }
        } catch (e: Refusal) {
            exchange.respond(e.status, ApiJson.error(e.status, e.reason))
        }
    }

    private fun answer(exchange: Exchange, route: String) {
        if (route == "POST /token" || route == "POST /revoke") {
            val (status, body) = token(exchange, route)
            exchange.respond(status, body)
            return
        }
        if (route !in METHODS) throw Refusal(404, "notFound")
        authorize(exchange, route)
        if (route == "GET liveChat/messages/stream") {
            stream(exchange)
            return
        }
        val body = reply(exchange, route)
        exchange.respond(if (body == null) 204 else 200, body?.toString().orEmpty())
    }

    private fun authorize(exchange: Exchange, route: String) {
        val bearer = exchange.headers["authorization"]?.removePrefix("Bearer ")
        val key = exchange.headers["x-goog-api-key"] ?: exchange.query["key"]
        when {
            bearer == validAccessToken -> return
            bearer != null -> throw Refusal(401, "authError")
            key == null -> throw Refusal(401, "required")
            key != validApiKey -> throw Refusal(400, "API_KEY_INVALID")
            route !in KEY_ROUTES -> throw Refusal(401, "required")
        }
        val chat = exchange.query["liveChatId"] ?: return
        val open = synchronized(lock) {
            broadcasts.values.any { chatId(it.id()) == chat && it.child("status").text("privacyStatus") != "private" }
        }
        if (!open && rooms.containsKey(chat)) throw Refusal(403, "forbidden")
    }

    private fun token(exchange: Exchange, route: String): Pair<Int, String> {
        val form = exchange.body.split('&').associate { it.substringBefore('=') to it.substringAfter('=') }
        if (route == "POST /revoke") {
            validAccessToken = "revoked-${serial.incrementAndGet()}"
            return 200 to "{}"
        }
        if (form["refresh_token"] != validRefreshToken) return 400 to """{"error":"invalid_grant"}"""
        validAccessToken = "access-${serial.incrementAndGet() + 1}"
        return 200 to """{"access_token":"$validAccessToken","expires_in":3599,"token_type":"Bearer","scope":"https://www.googleapis.com/auth/youtube.force-ssl"}"""
    }

    /** 応答の本文。本文の無い 204 なら null。 */
    private fun reply(exchange: Exchange, route: String): JsonObject? {
        val query = exchange.query
        if (route == THUMBNAIL) return setThumbnail(exchange)
        val body = if (exchange.body.isEmpty()) JsonObject(emptyMap()) else Json.parseToJsonElement(exchange.body) as JsonObject
        if (route == "GET liveChat/messages") return list(query)
        return synchronized(lock) {
            when (route) {
                "GET channels" -> items(listOf(CHANNEL), query)
                "GET videos" -> items(query.ids().mapNotNull { broadcasts[it]?.let(::video) }, query)
                "GET liveBroadcasts" -> items(findBroadcasts(query), query)
                "POST liveBroadcasts" -> insertBroadcast(body).parts(query)
                "DELETE liveBroadcasts" -> deleteBroadcast(query)
                "POST liveBroadcasts/cuepoint" -> insertCuepoint(query, body)
                "GET liveChat/moderators" -> listModerators(query)
                "POST liveChat/moderators" -> insertModerator(body)
                "DELETE liveChat/moderators" -> {
                    moderators.remove(query["id"])
                    null
                }
                "GET videoCategories" -> categories(query)
                "PUT liveBroadcasts" -> updateBroadcast(body, query).parts(query)
                "POST liveBroadcasts/bind" -> bind(query).parts(query)
                "POST liveBroadcasts/transition" -> transition(query).parts(query)
                "GET liveStreams" -> items(
                    if (query["mine"] == "true") streams.values.toList() else query.ids().mapNotNull { streams[it] }, query,
                )
                "POST liveStreams" -> insertStream(body).parts(query)
                "POST liveChat/messages" -> insertMessage(body)
                "DELETE liveChat/messages" -> deleteMessage(query)
                "POST liveChat/bans" -> insertBan(body)
                "DELETE liveChat/bans" -> {
                    bans.remove(query["id"]) ?: throw Refusal(400, "invalidLiveChatBanId")
                    null
                }
                else -> throw Refusal(404, "notFound")
            }
        }
    }

    // ---- 配信枠 ----

    private fun putBroadcast(id: String, snippet: JsonObject, status: JsonObject, details: JsonObject): JsonObject {
        val room = ChatRoom(chatId(id), OWNER, options.keepMessages)
        rooms[room.id] = room
        return buildJsonObject {
            put("kind", "youtube#liveBroadcast")
            put("id", id)
            put("snippet", snippet + ("liveChatId" to JsonPrimitive(room.id)))
            put("status", status)
            put("contentDetails", details)
        }.also { broadcasts[id] = it }
    }

    private fun insertBroadcast(body: JsonObject): JsonObject {
        val snippet = body.child("snippet")
        val title = snippet.text("title") ?: throw Refusal(400, "titleRequired")
        if (title.length !in 1..100) throw Refusal(400, "invalidTitle")
        val start = snippet.text("scheduledStartTime") ?: throw Refusal(400, "scheduledStartTimeRequired")
        if (Instant.parse(start) <= Instant.now()) throw Refusal(400, "invalidScheduledStartTime")
        val privacy = body.child("status").text("privacyStatus") ?: throw Refusal(400, "privacyStatusRequired")
        return putBroadcast(
            newId("fakelive"),
            snippet = snippet,
            status = body.child("status") + mapOf("privacyStatus" to JsonPrimitive(privacy), "lifeCycleStatus" to JsonPrimitive("created")),
            details = buildJsonObject {
                put("enableAutoStart", false)
                put("enableAutoStop", false)
                put("enableDvr", true)
                put("latencyPreference", "normal")
                putJsonObject("monitorStream") { put("enableMonitorStream", true) }
            } + body.child("contentDetails"),
        )
    }

    private fun deleteBroadcast(query: Map<String, String>): JsonObject? {
        val id = query["id"] ?: throw Refusal(400, "idRequired")
        if (broadcast(id).child("status").text("lifeCycleStatus") !in setOf("created", "ready", "complete")) {
            throw Refusal(403, "liveBroadcastDeletionNotAllowed")
        }
        broadcasts -= id
        return null
    }

    private fun setThumbnail(exchange: Exchange): JsonObject {
        val id = exchange.query["videoId"] ?: throw Refusal(400, "required")
        if (exchange.headers["content-type"] !in setOf("image/jpeg", "image/png")) throw Refusal(400, "mediaBodyRequired")
        if (exchange.bytes.size < 4) throw Refusal(400, "invalidImage")
        synchronized(lock) {
            if (id !in broadcasts) throw Refusal(404, "videoNotFound")
            images[id] = exchange.bytes
        }
        return buildJsonObject {
            put("kind", "youtube#thumbnailSetResponse")
            put("items", JsonArray(emptyList()))
        }
    }

    // ---- 広告 ----

    private fun monetization(id: String): JsonObject =
        broadcasts[id]?.get("monetizationDetails") as? JsonObject ?: buildJsonObject {
            put("adsMonetizationStatus", "on")
            put("eligibleForAdsMonetization", true)
            putJsonObject("cuepointSchedule") { put("enabled", false) }
        }

    private fun insertCuepoint(query: Map<String, String>, body: JsonObject): JsonObject {
        val broadcast = broadcast(query["id"] ?: throw Refusal(400, "idRequired"))
        if (body.text("cueType") != "cueTypeAd") throw Refusal(400, "cueTypeRequired")
        if (!options.monetized) throw Refusal(403, "modificationNotAllowed")
        if (broadcast.child("status").text("lifeCycleStatus") != "live") throw Refusal(400, "broadcastNotStreaming")
        cuepoints += broadcast.id()
        return body + ("id" to JsonPrimitive(newId("cue")))
    }

    /** 本物と同じ決まりで断る（必ず要る欄・同時に書けない欄・間隔の範囲・6分きざみの切り下げ）。 */
    private fun changedMonetization(id: String, change: JsonObject): JsonObject {
        if (!options.monetized) throw Refusal(403, "monetizationDetailsModificationNotAllowed")
        if ("eligibleForAdsMonetization" in change) throw Refusal(400, "invalidEligibleForAdsMonetization")
        val on = when (change.text("adsMonetizationStatus")) {
            "on" -> true
            "off" -> false
            else -> throw Refusal(400, "AdsMonetizationStatusRequired")
        }
        val schedule = change["cuepointSchedule"] as? JsonObject
        if (!on && schedule != null) throw Refusal(400, "invalidAdsMonetizationOffWithCuepointSchedule")
        if (on && schedule == null) throw Refusal(400, "invalidAdsMonetizationOnWithNoCuepointSchedule")
        if (on && "enabled" !in schedule!!) throw Refusal(400, "CuepointScheduleEnabledRequired")
        val creator = schedule?.get("creatorCuepointConfig") as? JsonObject
        if (schedule?.flag("enabled") == true && (creator == null) == ("ytOptimizedCuepointConfig" !in schedule)) throw Refusal(400, "invalidEnabledTrueWithNotOneAaOption")
        if (schedule?.flag("enabled") == false && creator != null) throw Refusal(400, "invalidEnabledFalseWithOtherFields")
        val stored = creator?.let {
            val seconds = it.text("repeatIntervalSecs")?.toInt()
            if (seconds == null || "scheduleStrategy" !in it) throw Refusal(400, "invalidCreatorCuepointConfigMissingFields")
            if (seconds !in 360..3_600) throw Refusal(400, "invalidCreatorCuepointConfigRepeatIntervalSecs")
            schedule + ("creatorCuepointConfig" to it + ("repeatIntervalSecs" to JsonPrimitive(seconds / 360 * 360)))
        } ?: schedule
        return monetization(id) + change + (if (stored == null) emptyMap() else mapOf("cuepointSchedule" to stored))
    }

    // ---- 管理者と分類 ----

    private fun listModerators(query: Map<String, String>): JsonObject {
        room(query["liveChatId"])
        return items(moderators.map { (id, channel) -> moderator(id, channel) }, query)
    }

    private fun insertModerator(body: JsonObject): JsonObject {
        val snippet = body.child("snippet")
        room(snippet.text("liveChatId"))
        val channel = snippet.child("moderatorDetails").text("channelId") ?: throw Refusal(400, "MISSING_REQUIRED_FIELD")
        if (channel == OWNER || channel in bans.values) throw Refusal(400, "INSERTION_NOT_ALLOWED")
        val id = moderators.entries.firstOrNull { it.value == channel }?.key ?: newId("moderator").also { moderators[it] = channel }
        return moderator(id, channel)
    }

    private fun moderator(id: String, channel: String): JsonObject = buildJsonObject {
        put("kind", "youtube#liveChatModerator")
        put("id", id)
        putJsonObject("snippet") {
            putJsonObject("moderatorDetails") {
                put("channelId", channel)
                put("displayName", "見本 $channel")
            }
        }
    }

    private fun categories(query: Map<String, String>): JsonObject {
        if (query["regionCode"].isNullOrEmpty()) throw Refusal(400, "missingRequiredParameter")
        return buildJsonObject {
            put(
                "items",
                JsonArray(
                    CATEGORIES.map { (id, title, assignable) ->
                        buildJsonObject {
                            put("id", id)
                            putJsonObject("snippet") {
                                put("title", title)
                                put("assignable", assignable)
                            }
                        }
                    },
                ),
            )
        }
    }

    /** 本物と同じく、[query] の `part` に書いた部分だけを直す。必ず要る欄が無ければ断る。 */
    private fun updateBroadcast(body: JsonObject, query: Map<String, String>): JsonObject {
        val id = body.text("id") ?: throw Refusal(400, "idRequired")
        var broadcast = broadcast(id)
        val parts = query["part"].orEmpty().split(',')
        if ("snippet" in parts) {
            val snippet = body.child("snippet")
            if ("scheduledStartTime" !in snippet) throw Refusal(400, "scheduledStartTimeRequired")
            broadcast += "snippet" to broadcast.child("snippet") + snippet
        }
        if ("status" in parts) {
            if ("selfDeclaredMadeForKids" in body.child("status")) throw Refusal(403, "selfDeclaredMadeForKidsModificationNotAllowed")
            broadcast += "status" to broadcast.child("status") + body.child("status")
        }
        if ("contentDetails" in parts) {
            val details = body.child("contentDetails")
            val monitor = details.child("monitorStream")
            if ("enableMonitorStream" !in monitor) throw Refusal(400, "enableMonitorStreamRequired")
            val waiting = broadcast.child("status").text("lifeCycleStatus") in setOf("created", "ready")
            if (!waiting && "latencyPreference" in details && details.text("latencyPreference") != broadcast.child("contentDetails").text("latencyPreference")) {
                throw Refusal(400, "MODIFICATION_NOT_ALLOWED")
            }
            if (monitor.flag("enableMonitorStream") && "broadcastStreamDelayMs" !in monitor) throw Refusal(400, "broadcastStreamDelayMsRequired")
            broadcast += "contentDetails" to broadcast.child("contentDetails") + details
        }
        if ("monetizationDetails" in parts) {
            broadcast += "monetizationDetails" to changedMonetization(id, body.child("monetizationDetails"))
        }
        broadcasts[id] = broadcast
        return broadcast
    }

    private fun findBroadcasts(query: Map<String, String>): List<JsonObject> {
        if (listOf("broadcastStatus", "id", "mine").count { it in query } != 1) throw Refusal(400, "incompatibleParameters")
        if ("id" in query) {
            return query.ids().mapNotNull { broadcasts[it] }
                .map { if (options.monetized) it + ("monetizationDetails" to monetization(it.id())) else it }
        }
        val wanted = when (query["broadcastStatus"]) {
            "active" -> setOf("live")
            "upcoming" -> setOf("created", "ready", "testing", "testStarting")
            "completed" -> setOf("complete")
            else -> null
        }
        return broadcasts.values.filter { wanted == null || it.child("status").text("lifeCycleStatus") in wanted }
    }

    private fun bind(query: Map<String, String>): JsonObject {
        val id = query["id"] ?: throw Refusal(400, "idRequired")
        val broadcast = broadcast(id)
        val stream = streams[query["streamId"]] ?: throw Refusal(404, "liveStreamNotFound")
        val state = broadcast.child("status").text("lifeCycleStatus")
        if (state !in setOf("created", "ready")) throw Refusal(403, "liveBroadcastBindingNotAllowed")
        broadcasts[id] = broadcast +
            ("contentDetails" to broadcast.child("contentDetails") + ("boundStreamId" to JsonPrimitive(stream.id()))) +
            ("status" to broadcast.child("status") + ("lifeCycleStatus" to JsonPrimitive("ready")))
        return broadcast(id)
    }

    private fun transition(query: Map<String, String>): JsonObject {
        val id = query["id"] ?: throw Refusal(400, "idRequired")
        val to = query["broadcastStatus"] ?: throw Refusal(400, "statusRequired")
        val broadcast = broadcast(id)
        val state = broadcast.child("status").text("lifeCycleStatus")
        val monitored = broadcast.child("contentDetails").child("monitorStream").flag("enableMonitorStream")
        val ingest = streams[broadcast.child("contentDetails").text("boundStreamId")]?.child("status")?.text("streamStatus")
        val target = if (to == "testing") "testStarting" else to
        when {
            state == to -> throw Refusal(403, "redundantTransition")
            to == "complete" && state !in setOf("live", "testing") -> throw Refusal(403, "invalidTransition")
            to == "complete" -> Unit
            state == "complete" -> throw Refusal(403, "invalidTransition")
            ingest != "active" -> throw Refusal(403, "errorStreamInactive")
            to == "testing" && !monitored -> throw Refusal(403, "invalidTransition")
            to == "live" && monitored && state != "testing" -> throw Refusal(403, "invalidTransition")
        }
        move(id, target)
        // 本物は5〜10秒かけて移る。ここでは、次に読まれたときには移り終わっていることにする。
        val answer = broadcast(id)
        if (target == "testStarting") move(id, "testing")
        return answer
    }

    private fun move(id: String, state: String) {
        val broadcast = broadcast(id)
        val stamp = when (state) {
            "live" -> mapOf("actualStartTime" to JsonPrimitive(now()))
            "complete" -> mapOf("actualEndTime" to JsonPrimitive(now()))
            else -> emptyMap()
        }
        broadcasts[id] = broadcast +
            ("status" to broadcast.child("status") + ("lifeCycleStatus" to JsonPrimitive(state))) +
            ("snippet" to broadcast.child("snippet") + stamp)
        if (state == "complete") rooms.getValue(chatId(id)).end()
    }

    private fun broadcast(id: String): JsonObject = broadcasts[id] ?: throw Refusal(404, "liveBroadcastNotFound")

    private fun video(broadcast: JsonObject): JsonObject {
        val live = broadcast.child("status").text("lifeCycleStatus") == "live"
        val (viewers, likes) = statistics[broadcast.id()] ?: (10_000L to 0L)
        return buildJsonObject {
            put("kind", "youtube#video")
            put("id", broadcast.id())
            putJsonObject("snippet") { put("title", broadcast.child("snippet").text("title")) }
            putJsonObject("liveStreamingDetails") {
                if (live) {
                    put("activeLiveChatId", chatId(broadcast.id()))
                    if (viewers != null) put("concurrentViewers", viewers.toString())
                }
            }
            putJsonObject("statistics") {
                put("viewCount", "12345")
                if (likes != null) put("likeCount", likes.toString())
            }
        }
    }

    private fun insertStream(body: JsonObject): JsonObject {
        val cdn = body.child("cdn")
        for (name in listOf("ingestionType", "resolution", "frameRate")) if (name !in cdn) throw Refusal(400, "${name}Required")
        val id = newId("fakestream")
        return buildJsonObject {
            put("kind", "youtube#liveStream")
            put("id", id)
            put("snippet", body.child("snippet") + ("publishedAt" to JsonPrimitive(now())))
            put("cdn", cdn + ("ingestionInfo" to buildJsonObject {
                put("streamName", KEY_PREFIX + id)
                put("ingestionAddress", "rtmp://127.0.0.1:1935/live2")
                put("rtmpsIngestionAddress", options.ingestUrl)
                put("rtmpsBackupIngestionAddress", options.ingestUrl + "?backup=1")
            }))
            putJsonObject("status") {
                put("streamStatus", "ready")
                putJsonObject("healthStatus") { put("status", "noData") }
            }
            put("contentDetails", body.child("contentDetails"))
        }.also { streams[id] = it }
    }

    // ---- コメント ----

    private fun insertMessage(body: JsonObject): JsonObject {
        val snippet = body.child("snippet")
        val room = room(snippet.text("liveChatId"))
        val text = snippet.child("textMessageDetails").text("messageText") ?: throw Refusal(400, "MISSING_REQUIRED_FIELD")
        if (text.length > MAX_MESSAGE) throw Refusal(400, "INVALID_REQUEST_METADATA")
        val event = ChatEvent.Text(newId("sent"), System.currentTimeMillis(), ChatAuthor(OWNER, "見本の配信者", isOwner = true), text)
        room.post(listOf(event))
        return ApiJson.message(event, room.id, OWNER)
    }

    private fun deleteMessage(query: Map<String, String>): JsonObject? {
        val id = query["id"] ?: throw Refusal(400, "required")
        val room = rooms.values.firstOrNull { it.has(id) } ?: throw Refusal(404, "liveChatMessageNotFound")
        room.post(listOf(ChatEvent.Deleted(id, System.currentTimeMillis())))
        return null
    }

    private fun insertBan(body: JsonObject): JsonObject {
        val snippet = body.child("snippet")
        val room = room(snippet.text("liveChatId"))
        val channel = snippet.child("bannedUserDetails").text("channelId") ?: throw Refusal(400, "MISSING_REQUIRED_FIELD")
        if (channel == OWNER) throw Refusal(403, "liveChatBanInsertionNotAllowed")
        val seconds = if (snippet.text("type") == "temporary") snippet.text("banDurationSeconds")?.toLong() ?: 300 else null
        val id = newId("ban")
        bans[id] = channel
        room.post(listOf(ChatEvent.UserBanned(newId("banned"), System.currentTimeMillis(), channel, seconds)))
        return buildJsonObject {
            put("kind", "youtube#liveChatBan")
            put("id", id)
            put("snippet", snippet)
        }
    }

    private fun list(query: Map<String, String>): JsonObject {
        val room = room(query["liveChatId"])
        val nowMs = System.currentTimeMillis()
        val before = lastListAtMs.put(room.id, nowMs)
        // 往復の揺れのぶんだけ大目に見る。
        if (before != null && nowMs - before < options.pollingIntervalMs - 50) throw Refusal(403, "rateLimitExceeded")
        val slice = room.read(startPosition(room, query["pageToken"]), maxResults(query)) ?: throw Refusal(400, "pageTokenInvalid")
        return Json.parseToJsonElement(page(room, slice, options.pollingIntervalMs)) as JsonObject
    }

    private fun stream(exchange: Exchange) {
        val room = room(exchange.query["liveChatId"])
        val max = maxResults(exchange.query)
        var position = startPosition(room, exchange.query["pageToken"])
        var slice = room.read(position, max) ?: throw Refusal(400, "pageTokenInvalid")
        val deadline = System.nanoTime() + options.streamSeconds * 1_000_000_000L
        streaming += exchange
        try {
            exchange.beginChunks()
            exchange.chunk("[" + page(room, slice, null))
            position = slice.next
            while (System.nanoTime() < deadline && !room.isEnded) {
                room.await(position, deadline)
                if (options.pushIntervalMs > 0 && room.end > position) Thread.sleep(options.pushIntervalMs)
                slice = room.read(position, max) ?: break
                if (slice.items.isEmpty()) continue
                exchange.chunk("," + page(room, slice, null))
                position = slice.next
            }
            exchange.chunk("]")
            exchange.endChunks()
        } finally {
            streaming -= exchange
        }
    }

    private fun startPosition(room: ChatRoom, token: String?): Long {
        if (token == null) return room.recent(options.historySize)
        val position = token.removePrefix("p").toLongOrNull()?.takeIf { it <= room.end } ?: throw Refusal(400, "pageTokenInvalid")
        return if (options.redeliverOnReopen > 0) room.rewind(position, options.redeliverOnReopen) else position
    }

    private fun maxResults(query: Map<String, String>): Int = (query["maxResults"]?.toInt() ?: 500).coerceIn(200, 2_000)

    /** 件数が多いので、組み立て済みの文字をつなぐだけにする。 */
    private fun page(room: ChatRoom, slice: ChatRoom.Slice, pollingMs: Long?): String = buildString {
        append("""{"kind":"youtube#liveChatMessageListResponse","etag":"etag",""")
        if (pollingMs != null) append(""""pollingIntervalMillis":$pollingMs,""")
        append(""""pageInfo":{"totalResults":${slice.items.size},"resultsPerPage":${slice.items.size}},""")
        append(""""nextPageToken":"p${slice.next}","items":[""")
        slice.items.joinTo(this, ",")
        append("]")
        room.activePoll?.let { append(""","activePollItem":$it""") }
        append("}")
    }

    private fun room(id: String?): ChatRoom {
        val room = rooms[id ?: throw Refusal(400, "required")] ?: throw Refusal(404, "liveChatNotFound")
        if (room.isEnded) throw Refusal(403, "liveChatEnded")
        return room
    }

    // ---- 小道具 ----

    private fun items(all: List<JsonObject>, query: Map<String, String>): JsonObject {
        val size = query["maxResults"]?.toInt() ?: 5
        val from = query["pageToken"]?.toInt() ?: 0
        val shown = if ("id" in query) all else all.drop(from).take(size)
        return buildJsonObject {
            if ("id" !in query && from + size < all.size) put("nextPageToken", (from + size).toString())
            put("items", JsonArray(shown.map { it.parts(query) }))
        }
    }

    /** 本物と同じく、頼まれた `part` だけを返す。 */
    private fun JsonObject.parts(query: Map<String, String>): JsonObject {
        val parts = query["part"]?.split(',') ?: throw Refusal(400, "missingRequiredParameter")
        return JsonObject(filterKeys { it in parts || it == "kind" || it == "id" })
    }

    private fun newId(prefix: String): String = "$prefix-${serial.incrementAndGet()}"

    private companion object {
        const val OWNER = "UC-fake-owner"
        const val KEY_PREFIX = "fake-key-"
        const val MAX_MESSAGE = 200
        const val THUMBNAIL = "POST thumbnails/set"

        /** 番号・名前・動画に付けられるか。 */
        val CATEGORIES = listOf(
            Triple("20", "ゲーム", true),
            Triple("22", "ブログ", true),
            Triple("24", "エンターテイメント", true),
            Triple("30", "映画", false),
        )

        val CHANNEL = buildJsonObject {
            put("kind", "youtube#channel")
            put("id", OWNER)
            putJsonObject("snippet") {
                put("title", "見本の配信者")
                putJsonObject("thumbnails") { putJsonObject("default") { put("url", "https://example.invalid/owner.png") } }
            }
        }

        val METHODS = mapOf(
            "GET channels" to ApiMethod.CHANNELS_LIST,
            "GET videos" to ApiMethod.VIDEOS_LIST,
            "GET liveBroadcasts" to ApiMethod.BROADCASTS_LIST,
            "POST liveBroadcasts" to ApiMethod.BROADCASTS_INSERT,
            "PUT liveBroadcasts" to ApiMethod.BROADCASTS_UPDATE,
            "POST liveBroadcasts/bind" to ApiMethod.BROADCASTS_BIND,
            "DELETE liveBroadcasts" to ApiMethod.BROADCASTS_DELETE,
            "POST liveBroadcasts/cuepoint" to ApiMethod.BROADCASTS_INSERT_CUEPOINT,
            "GET liveChat/moderators" to ApiMethod.CHAT_MODERATORS_LIST,
            "POST liveChat/moderators" to ApiMethod.CHAT_MODERATORS_INSERT,
            "DELETE liveChat/moderators" to ApiMethod.CHAT_MODERATORS_DELETE,
            "GET videoCategories" to ApiMethod.VIDEO_CATEGORIES_LIST,
            THUMBNAIL to ApiMethod.THUMBNAILS_SET,
            "POST liveBroadcasts/transition" to ApiMethod.BROADCASTS_TRANSITION,
            "GET liveStreams" to ApiMethod.STREAMS_LIST,
            "POST liveStreams" to ApiMethod.STREAMS_INSERT,
            "GET liveChat/messages/stream" to ApiMethod.CHAT_STREAM_LIST,
            "GET liveChat/messages" to ApiMethod.CHAT_LIST,
            "POST liveChat/messages" to ApiMethod.CHAT_INSERT,
            "DELETE liveChat/messages" to ApiMethod.CHAT_DELETE,
            "POST liveChat/bans" to ApiMethod.CHAT_BAN_INSERT,
            "DELETE liveChat/bans" to ApiMethod.CHAT_BAN_DELETE,
        )
        val KEY_ROUTES = setOf("GET videos", "GET liveChat/messages/stream", "GET liveChat/messages")

        fun chatId(broadcastId: String) = "chat-$broadcastId"

        fun now(): String = Instant.now().toString()

        fun Map<String, String>.ids(): List<String> = get("id").orEmpty().split(',').filter(String::isNotEmpty)

        operator fun JsonObject.plus(more: Map<String, JsonElement>): JsonObject = JsonObject((this as Map<String, JsonElement>).toMutableMap().apply { putAll(more) })

        operator fun JsonObject.plus(pair: Pair<String, JsonElement>): JsonObject = this + mapOf(pair)

        fun JsonObject.child(name: String): JsonObject = this[name] as? JsonObject ?: JsonObject(emptyMap())

        fun JsonObject.text(name: String): String? = (this[name] as? JsonPrimitive)?.contentOrNull

        fun JsonObject.flag(name: String): Boolean = text(name) == "true"

        fun JsonObject.id(): String = checkNotNull(text("id"))
    }
}
