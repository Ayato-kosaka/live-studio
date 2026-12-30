package app.livecaster.core.youtube

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject

/**
 * YouTube Data API v3 による [StudioApi]。
 * 欄と条件の出所: https://developers.google.com/youtube/v3/live/docs と https://developers.google.com/youtube/v3/docs （2026-12-30 確認）
 */
class YouTubeStudioApi(
    transport: HttpTransport,
    session: AuthSession,
    quota: QuotaLedger,
    origin: String = YOUTUBE_API_ORIGIN,
) : StudioApi {
    private val http = YouTubeHttp(transport, ApiCredential.User(session), quota, origin)

    // ---- 枠の設定

    override suspend fun categories(region: String, language: String): List<VideoCategory> =
        http.get(ApiMethod.VIDEO_CATEGORIES_LIST, "videoCategories", "part" to "id,snippet", "regionCode" to region, "hl" to language)
            .items()
            // 一覧には、動画に付けられないもの（映画・予告編 など）も入っている。
            .filter { it.child("snippet").flag("assignable") }
            .mapNotNull { item ->
                val id = item.text("id") ?: return@mapNotNull null
                VideoCategory(id, item.child("snippet").text("title") ?: return@mapNotNull null)
            }

    override suspend fun applyDetails(broadcastId: String, description: String, categoryId: String?) {
        val current = http.broadcast(broadcastId)
        http.updateBroadcast(
            current,
            mapOf(
                "snippet" to current.snippetWith {
                    put("description", description)
                    if (categoryId != null) put("categoryId", categoryId)
                },
            ),
        )
    }

    override suspend fun applyPlayback(broadcastId: String, latency: Latency, dvr: Boolean) {
        val current = http.broadcast(broadcastId)
        http.updateBroadcast(
            current,
            mapOf(
                "contentDetails" to current.detailsWith {
                    put(
                        "latencyPreference",
                        when (latency) {
                            Latency.NORMAL -> "normal"
                            Latency.LOW -> "low"
                            Latency.ULTRA_LOW -> "ultraLow"
                        },
                    )
                    put("enableDvr", dvr)
                },
            ),
        )
    }

    override suspend fun setThumbnail(broadcastId: String, image: ThumbnailImage) {
        http.upload(ApiMethod.THUMBNAILS_SET, "thumbnails/set", image.bytes, image.contentType, "videoId" to broadcastId)
    }

    override suspend fun deleteBroadcast(broadcastId: String) {
        try {
            http.write(ApiMethod.BROADCASTS_DELETE, HttpMethod.DELETE, "liveBroadcasts", null, "id" to broadcastId)
        } catch (e: LiveApiException) {
            if (e.error != LiveApiError.NOT_FOUND) throw e
        }
    }

    // ---- 広告

    override suspend fun ads(broadcastId: String): AdStatus? = try {
        http.broadcast(broadcastId, AD_PARTS).toAdStatus()
    } catch (e: LiveApiException) {
        // 収益化していないチャンネルが欄ごと断られるときも、使えないのと同じ。
        if (e.error != LiveApiError.FORBIDDEN && e.error != LiveApiError.INVALID_REQUEST) throw e
        null
    }

    override suspend fun insertAd(broadcastId: String) {
        val body = buildJsonObject { put("cueType", "cueTypeAd") }
        http.write(ApiMethod.BROADCASTS_INSERT_CUEPOINT, HttpMethod.POST, "liveBroadcasts/cuepoint", body, "id" to broadcastId)
    }

    override suspend fun setAdSchedule(broadcastId: String, schedule: AdSchedule): AdStatus {
        require(schedule != AdSchedule.ByYouTube) { "YouTube に任せる設定は Studio で選ぶ" }
        val current = http.broadcast(broadcastId, AD_PARTS)
        val status = current.toAdStatus() ?: throw LiveApiException(LiveApiError.FORBIDDEN, "notEligibleForAds")
        if (!status.on) throw LiveApiException(LiveApiError.INVALID_TRANSITION, "adsOff")
        val before = current.child("monetizationDetails").child("cuepointSchedule").child("creatorCuepointConfig")
        val change = buildJsonObject {
            // 書かないと断られ、off と書くと収益化が切れる。読んだときに on だった枠だけに、on のまま送る。
            put("adsMonetizationStatus", "on")
            putJsonObject("cuepointSchedule") {
                put("enabled", schedule is AdSchedule.Every)
                if (schedule is AdSchedule.Every) {
                    putJsonObject("creatorCuepointConfig") {
                        put("scheduleStrategy", before.text("scheduleStrategy") ?: "concurrent")
                        put("repeatIntervalSecs", schedule.seconds)
                    }
                }
            }
        }
        val reply = http.write(
            ApiMethod.BROADCASTS_UPDATE, HttpMethod.PUT, "liveBroadcasts",
            JsonObject(mapOf("id" to current.getValue("id"), "monetizationDetails" to change)),
            "part" to "id,monetizationDetails",
        )
        return reply.toAdStatus() ?: AdStatus(on = true, schedule)
    }

    private fun JsonObject.toAdStatus(): AdStatus? {
        val details = child("monetizationDetails")
        if (!details.flag("eligibleForAdsMonetization")) return null
        val schedule = details.child("cuepointSchedule")
        val seconds = schedule.child("creatorCuepointConfig").text("repeatIntervalSecs")?.toIntOrNull()
        return AdStatus(
            on = details.text("adsMonetizationStatus") == "on",
            schedule = when {
                !schedule.flag("enabled") -> AdSchedule.Off
                seconds != null && seconds in AdSchedule.Every.MIN_SEC..AdSchedule.Every.MAX_SEC -> AdSchedule.Every(seconds)
                else -> AdSchedule.ByYouTube
            },
        )
    }

    // ---- 管理者

    override suspend fun moderators(liveChatId: String): List<Moderator> =
        http.pages(ApiMethod.CHAT_MODERATORS_LIST, "liveChat/moderators", "part" to "id,snippet", "liveChatId" to liveChatId, maxPages = 2)
            .mapNotNull { it.toModerator() }

    override suspend fun addModerator(liveChatId: String, channelId: String): Moderator {
        val body = buildJsonObject {
            putJsonObject("snippet") {
                put("liveChatId", liveChatId)
                putJsonObject("moderatorDetails") { put("channelId", channelId) }
            }
        }
        return http.write(ApiMethod.CHAT_MODERATORS_INSERT, HttpMethod.POST, "liveChat/moderators", body, "part" to "id,snippet")
            .toModerator() ?: throw YouTubeHttp.malformed()
    }

    override suspend fun removeModerator(moderatorId: String) {
        http.write(ApiMethod.CHAT_MODERATORS_DELETE, HttpMethod.DELETE, "liveChat/moderators", null, "id" to moderatorId)
    }

    private fun JsonObject.toModerator(): Moderator? {
        val details = child("snippet").child("moderatorDetails")
        return Moderator(
            id = text("id") ?: return null,
            channelId = details.text("channelId") ?: return null,
            name = details.text("displayName").orEmpty(),
        )
    }

    // ---- 数

    override suspend fun statistics(broadcastId: String): LiveStatistics {
        val video = http.get(ApiMethod.VIDEOS_LIST, "videos", "part" to "liveStreamingDetails,statistics", "id" to broadcastId)
            .items().firstOrNull()
        return LiveStatistics(
            viewers = video?.child("liveStreamingDetails")?.text("concurrentViewers")?.toLongOrNull(),
            likes = video?.child("statistics")?.text("likeCount")?.toLongOrNull(),
        )
    }

    override suspend fun pastBroadcasts(): List<Broadcast> =
        http.pages(ApiMethod.BROADCASTS_LIST, "liveBroadcasts", "part" to BROADCAST_PARTS, "broadcastStatus" to "completed", maxPages = 1)
            .map { it.toBroadcast() }
            .sortedByDescending { it.actualStartMs ?: it.scheduledStartMs ?: 0 }

    private companion object {
        /** 収益化の欄は、使えないチャンネルで断られることがある。ほかの操作を巻き込まないように、必ず分けて読む。 */
        const val AD_PARTS = "id,monetizationDetails"
    }
}
