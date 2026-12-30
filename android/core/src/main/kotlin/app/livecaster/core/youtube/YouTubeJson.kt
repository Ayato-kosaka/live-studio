package app.livecaster.core.youtube

import kotlinx.serialization.json.JsonObject
import java.time.Instant
import java.time.format.DateTimeParseException
import java.time.temporal.ChronoUnit

/** YouTube の応答と、アプリの型の行き来。必ず在るはずの欄が無ければ [YouTubeHttp.malformed]。 */

internal fun JsonObject.child(name: String): JsonObject = this[name].asObject() ?: JsonObject(emptyMap())

internal fun JsonObject.text(name: String): String? = this[name].asString()

internal fun JsonObject.flag(name: String): Boolean = text(name) == "true"

internal fun JsonObject.items(): List<JsonObject> = this["items"].asArray().mapNotNull { it.asObject() }

internal fun JsonObject.time(name: String): Long? = parseTime(text(name))

internal fun parseTime(text: String?): Long? = try {
    text?.let { Instant.parse(it).toEpochMilli() }
} catch (_: DateTimeParseException) {
    null
}

/** 秒までに切る。YouTube は秒より細かい予定時刻を持たない。 */
internal fun formatTime(epochMs: Long): String = Instant.ofEpochMilli(epochMs).truncatedTo(ChronoUnit.SECONDS).toString()

internal val Privacy.apiName: String get() = name.lowercase()

internal fun JsonObject.toBroadcast(): Broadcast {
    val snippet = child("snippet")
    val status = child("status")
    val details = child("contentDetails")
    return Broadcast(
        id = text("id") ?: throw YouTubeHttp.malformed(),
        title = snippet.text("title").orEmpty(),
        privacy = when (status.text("privacyStatus")) {
            "public" -> Privacy.PUBLIC
            "unlisted" -> Privacy.UNLISTED
            // 分からないときは、公開だと言わない。
            else -> Privacy.PRIVATE
        },
        status = when (status.text("lifeCycleStatus")) {
            "created" -> BroadcastStatus.CREATED
            "ready" -> BroadcastStatus.READY
            "testStarting" -> BroadcastStatus.TEST_STARTING
            "testing" -> BroadcastStatus.TESTING
            "liveStarting" -> BroadcastStatus.LIVE_STARTING
            "live" -> BroadcastStatus.LIVE
            "complete" -> BroadcastStatus.COMPLETE
            "revoked" -> BroadcastStatus.REVOKED
            else -> throw YouTubeHttp.malformed()
        },
        boundStreamId = details.text("boundStreamId"),
        liveChatId = snippet.text("liveChatId"),
        // Studio で時刻を決めずに作った枠は 1970-01-01 が入っている。
        scheduledStartMs = snippet.time("scheduledStartTime")?.takeIf { it > 0 },
        actualStartMs = snippet.time("actualStartTime"),
        autoStop = details.flag("enableAutoStop"),
    )
}

/** RTMPS の入口。`rtmpsIngestionAddress` が無い古い入口のための既定（仕様2章）。 */
private const val DEFAULT_RTMPS_URL = "rtmps://a.rtmps.youtube.com:443/live2"

internal fun JsonObject.toIngestStream(): IngestStream {
    val info = child("cdn").child("ingestionInfo")
    val status = child("status")
    val health = status.child("healthStatus")
    return IngestStream(
        id = text("id") ?: throw YouTubeHttp.malformed(),
        rtmpsUrl = info.text("rtmpsIngestionAddress") ?: DEFAULT_RTMPS_URL,
        backupRtmpsUrl = info.text("rtmpsBackupIngestionAddress"),
        streamKey = Secret(info.text("streamName") ?: throw YouTubeHttp.malformed()),
        status = when (status.text("streamStatus")) {
            "active" -> IngestStatus.ACTIVE
            "ready", "created" -> IngestStatus.READY
            else -> IngestStatus.INACTIVE
        },
        health = when (health.text("status")) {
            "good" -> IngestHealth.GOOD
            "ok" -> IngestHealth.OK
            "bad" -> IngestHealth.BAD
            else -> IngestHealth.NO_DATA
        },
        issues = health["configurationIssues"].asArray().mapNotNull { it.asObject()?.text("type") },
    )
}
