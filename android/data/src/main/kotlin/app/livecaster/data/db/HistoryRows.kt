package app.livecaster.data.db

import androidx.room3.ColumnInfo
import androidx.room3.Entity
import androidx.room3.ForeignKey
import androidx.room3.Index

/*
 * history.db の表。正本は `testdata/db/history.sql`（iPhone と同じ表にするため）で、同じ表になることを試験で比べる。
 * 列の意味は `docs/data/database.md` 4章。種類の値は字のまま持ち、知らない字は読む側が飛ばす。
 */

/** ログインしているチャンネル。消すと、枠・分ごとの反応・投げ銭も続けて消える。 */
@Entity(
    tableName = "youtube_channel",
    primaryKeys = ["channel_id"],
)
internal data class ChannelRow(
    @ColumnInfo(name = "channel_id") val channelId: String,
    @ColumnInfo(name = "title") val title: String,
    @ColumnInfo(name = "avatar_url") val avatarUrl: String? = null,
    @ColumnInfo(name = "is_current", defaultValue = "0") val isCurrent: Long = 0,
    @ColumnInfo(name = "verified_at_ms") val verifiedAtMs: Long,
)

/** YouTube の配信枠。[expiresAtMs] は最初に保存した時刻から28日で、取り直しても延ばさない。 */
@Entity(
    tableName = "youtube_broadcast",
    primaryKeys = ["broadcast_id"],
    foreignKeys = [
        ForeignKey(entity = ChannelRow::class, parentColumns = ["channel_id"], childColumns = ["channel_id"], onDelete = ForeignKey.CASCADE),
    ],
    indices = [
        Index(value = ["expires_at_ms"], name = "index_youtube_broadcast_expires_at_ms"),
        Index(value = ["channel_id"], name = "index_youtube_broadcast_channel_id"),
    ],
)
internal data class BroadcastRow(
    @ColumnInfo(name = "broadcast_id") val broadcastId: String,
    @ColumnInfo(name = "channel_id") val channelId: String? = null,
    @ColumnInfo(name = "access") val access: String,
    @ColumnInfo(name = "title") val title: String,
    @ColumnInfo(name = "privacy") val privacy: String? = null,
    @ColumnInfo(name = "scheduled_start_ms") val scheduledStartMs: Long? = null,
    @ColumnInfo(name = "actual_start_ms") val actualStartMs: Long? = null,
    @ColumnInfo(name = "needs_complete", defaultValue = "0") val needsComplete: Long = 0,
    @ColumnInfo(name = "saved_at_ms") val savedAtMs: Long,
    @ColumnInfo(name = "expires_at_ms") val expiresAtMs: Long,
)

/** 配信1回。端末で測った値だけを持つ。 */
@Entity(
    tableName = "live_session",
    primaryKeys = ["session_id"],
    foreignKeys = [
        ForeignKey(entity = BroadcastRow::class, parentColumns = ["broadcast_id"], childColumns = ["broadcast_id"], onDelete = ForeignKey.SET_NULL),
    ],
    indices = [
        Index(value = ["broadcast_id"], name = "index_live_session_broadcast_id"),
        Index(value = ["state"], name = "index_live_session_state"),
        Index(value = ["started_at_ms"], name = "index_live_session_started_at_ms"),
    ],
)
internal data class SessionRow(
    @ColumnInfo(name = "session_id") val sessionId: String,
    @ColumnInfo(name = "broadcast_id") val broadcastId: String? = null,
    @ColumnInfo(name = "state") val state: String,
    @ColumnInfo(name = "destination") val destination: String,
    @ColumnInfo(name = "title_input") val titleInput: String? = null,
    @ColumnInfo(name = "orientation") val orientation: String,
    @ColumnInfo(name = "started_at_ms") val startedAtMs: Long,
    @ColumnInfo(name = "last_alive_at_ms") val lastAliveAtMs: Long,
    @ColumnInfo(name = "ended_at_ms") val endedAtMs: Long? = null,
    @ColumnInfo(name = "duration_ms", defaultValue = "0") val durationMs: Long = 0,
    @ColumnInfo(name = "device_model") val deviceModel: String,
    @ColumnInfo(name = "os_version") val osVersion: String,
    @ColumnInfo(name = "app_version") val appVersion: String,
    @ColumnInfo(name = "target_resolution") val targetResolution: String,
    @ColumnInfo(name = "target_fps") val targetFps: Long,
    @ColumnInfo(name = "target_kbps") val targetKbps: Long,
    @ColumnInfo(name = "sample_count", defaultValue = "0") val sampleCount: Long = 0,
    @ColumnInfo(name = "average_kbps", defaultValue = "0") val averageKbps: Long = 0,
    @ColumnInfo(name = "average_fps", defaultValue = "0") val averageFps: Double = 0.0,
    @ColumnInfo(name = "disconnects", defaultValue = "0") val disconnects: Long = 0,
    @ColumnInfo(name = "disconnected_ms", defaultValue = "0") val disconnectedMs: Long = 0,
    @ColumnInfo(name = "dropped_by_encoder", defaultValue = "0") val droppedByEncoder: Long = 0,
    @ColumnInfo(name = "dropped_by_network", defaultValue = "0") val droppedByNetwork: Long = 0,
    @ColumnInfo(name = "max_battery_c") val maxBatteryC: Double? = null,
    @ColumnInfo(name = "battery_percent_used") val batteryPercentUsed: Long? = null,
    @ColumnInfo(name = "severe_ms") val severeMs: Long? = null,
    @ColumnInfo(name = "recording_interrupted", defaultValue = "0") val recordingInterrupted: Long = 0,
)

/** 1分ごとの計測。 */
@Entity(
    tableName = "session_minute",
    primaryKeys = ["session_id", "minute_index"],
    foreignKeys = [
        ForeignKey(entity = SessionRow::class, parentColumns = ["session_id"], childColumns = ["session_id"], onDelete = ForeignKey.CASCADE),
    ],
)
internal data class MinuteRow(
    @ColumnInfo(name = "session_id") val sessionId: String,
    @ColumnInfo(name = "minute_index") val minuteIndex: Long,
    @ColumnInfo(name = "sample_count") val sampleCount: Long,
    @ColumnInfo(name = "connected_sec") val connectedSec: Long,
    @ColumnInfo(name = "average_kbps") val averageKbps: Long,
    @ColumnInfo(name = "average_fps") val averageFps: Double,
    @ColumnInfo(name = "max_queued_ms") val maxQueuedMs: Long,
    @ColumnInfo(name = "dropped_by_encoder", defaultValue = "0") val droppedByEncoder: Long = 0,
    @ColumnInfo(name = "dropped_by_network", defaultValue = "0") val droppedByNetwork: Long = 0,
    @ColumnInfo(name = "resolution") val resolution: String,
    @ColumnInfo(name = "target_fps") val targetFps: Long,
    @ColumnInfo(name = "thermal_level") val thermalLevel: String,
    @ColumnInfo(name = "max_battery_c") val maxBatteryC: Double? = null,
    @ColumnInfo(name = "battery_percent") val batteryPercent: Long? = null,
    @ColumnInfo(name = "average_cpu_percent") val averageCpuPercent: Double? = null,
    @ColumnInfo(name = "max_memory_mb") val maxMemoryMb: Long? = null,
    @ColumnInfo(name = "network_kind") val networkKind: String? = null,
)

/** 配信中の出来事。コメントの本文や人の名前は入れない。 */
@Entity(
    tableName = "session_event",
    primaryKeys = ["session_id", "seq"],
    foreignKeys = [
        ForeignKey(entity = SessionRow::class, parentColumns = ["session_id"], childColumns = ["session_id"], onDelete = ForeignKey.CASCADE),
    ],
)
internal data class EventRow(
    @ColumnInfo(name = "session_id") val sessionId: String,
    @ColumnInfo(name = "seq") val seq: Long,
    @ColumnInfo(name = "elapsed_ms") val elapsedMs: Long,
    @ColumnInfo(name = "kind") val kind: String,
    @ColumnInfo(name = "detail", defaultValue = "") val detail: String = "",
)

/** 録画の1本。中身はファイルのまま。 */
@Entity(
    tableName = "recording_file",
    primaryKeys = ["file_name"],
    foreignKeys = [
        ForeignKey(entity = SessionRow::class, parentColumns = ["session_id"], childColumns = ["session_id"], onDelete = ForeignKey.RESTRICT),
    ],
    indices = [
        Index(value = ["session_id"], name = "index_recording_file_session_id"),
    ],
)
internal data class RecordingRow(
    @ColumnInfo(name = "file_name") val fileName: String,
    @ColumnInfo(name = "session_id") val sessionId: String,
    @ColumnInfo(name = "part") val part: Long,
    @ColumnInfo(name = "state") val state: String,
    @ColumnInfo(name = "started_at_ms") val startedAtMs: Long,
    @ColumnInfo(name = "duration_ms") val durationMs: Long? = null,
    @ColumnInfo(name = "byte_size", defaultValue = "0") val byteSize: Long = 0,
    @ColumnInfo(name = "gallery_saved_at_ms") val gallerySavedAtMs: Long? = null,
)

/** YouTube から得た、1分ごとの反応。 */
@Entity(
    tableName = "youtube_minute",
    primaryKeys = ["session_id", "minute_index"],
    foreignKeys = [
        ForeignKey(entity = BroadcastRow::class, parentColumns = ["broadcast_id"], childColumns = ["broadcast_id"], onDelete = ForeignKey.CASCADE),
        ForeignKey(entity = SessionRow::class, parentColumns = ["session_id"], childColumns = ["session_id"], onDelete = ForeignKey.CASCADE),
    ],
    indices = [
        Index(value = ["broadcast_id"], name = "index_youtube_minute_broadcast_id"),
    ],
)
internal data class ReactionRow(
    @ColumnInfo(name = "session_id") val sessionId: String,
    @ColumnInfo(name = "minute_index") val minuteIndex: Long,
    @ColumnInfo(name = "broadcast_id") val broadcastId: String,
    @ColumnInfo(name = "viewers_max") val viewersMax: Long? = null,
    @ColumnInfo(name = "likes_last") val likesLast: Long? = null,
    @ColumnInfo(name = "chat_count", defaultValue = "0") val chatCount: Long = 0,
)

/** 投げ銭・加入の1件。普通のコメントは保存しない。 */
@Entity(
    tableName = "support_event",
    primaryKeys = ["support_id"],
    foreignKeys = [
        ForeignKey(entity = BroadcastRow::class, parentColumns = ["broadcast_id"], childColumns = ["broadcast_id"], onDelete = ForeignKey.CASCADE),
        ForeignKey(entity = SessionRow::class, parentColumns = ["session_id"], childColumns = ["session_id"], onDelete = ForeignKey.CASCADE),
    ],
    indices = [
        Index(value = ["broadcast_id", "published_at_ms"], name = "index_support_event_broadcast_id_published_at_ms"),
        Index(value = ["session_id", "published_at_ms"], name = "index_support_event_session_id_published_at_ms"),
    ],
)
internal data class SupportRow(
    @ColumnInfo(name = "support_id") val supportId: String,
    @ColumnInfo(name = "session_id") val sessionId: String,
    @ColumnInfo(name = "broadcast_id") val broadcastId: String,
    @ColumnInfo(name = "kind") val kind: String,
    @ColumnInfo(name = "published_at_ms") val publishedAtMs: Long,
    @ColumnInfo(name = "author_channel_id") val authorChannelId: String? = null,
    @ColumnInfo(name = "author_name") val authorName: String? = null,
    @ColumnInfo(name = "message") val message: String? = null,
    @ColumnInfo(name = "amount_micros") val amountMicros: Long? = null,
    @ColumnInfo(name = "currency") val currency: String? = null,
    @ColumnInfo(name = "amount_display") val amountDisplay: String? = null,
    @ColumnInfo(name = "tier") val tier: Long? = null,
    @ColumnInfo(name = "item_name") val itemName: String? = null,
    @ColumnInfo(name = "months") val months: Long? = null,
    @ColumnInfo(name = "gift_count") val giftCount: Long? = null,
    @ColumnInfo(name = "jewels") val jewels: Long? = null,
    @ColumnInfo(name = "combo_count") val comboCount: Long? = null,
    @ColumnInfo(name = "alerted", defaultValue = "0") val alerted: Long = 0,
    @ColumnInfo(name = "removed_at_ms") val removedAtMs: Long? = null,
)
