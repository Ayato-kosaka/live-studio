package app.livecaster.data

import app.livecaster.core.LiveCasterJson
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.metrics.SessionInsights
import app.livecaster.core.metrics.SessionSummary
import app.livecaster.core.scene.Orientation
import app.livecaster.core.youtube.YouTubeUrl
import app.livecaster.data.db.BroadcastRow
import app.livecaster.data.db.HistoryDao
import app.livecaster.data.db.ReactionRow
import app.livecaster.data.db.RecordingRow
import app.livecaster.data.db.SessionRow
import app.livecaster.store.Destination
import app.livecaster.store.JsonFile
import java.io.File
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement

/** 前の版の `recaps.json` の形。読むためだけに残す。 */
@Serializable
internal data class OldRecaps(
    /** 壊れた1回があっても、ほかの回を読むため、1つずつ開く。 */
    val recaps: List<JsonElement> = emptyList(),
)

@Serializable
internal data class OldRecap(
    val summary: SessionSummary,
    val title: String = "",
    val watchUrl: String? = null,
    val recordings: List<String> = emptyList(),
    val recordingInterrupted: Boolean = false,
    val leftOpenBroadcastId: String? = null,
    val insights: SessionInsights? = null,
)

/** 前の版の `open-session.json` の形。 */
@Serializable
internal data class OldOpenSession(
    val sessionId: String,
    val startedAtEpochMs: Long,
    val destination: Destination,
    val orientation: Orientation,
    val broadcastId: String? = null,
    val title: String = "",
    val insights: SessionInsights? = null,
)

/**
 * 前の版が JSON で残したまとめと途中の配信を、1回だけデータベースに移す（`docs/data/database.md` 7章）。
 *
 * 1つのファイルを1つの取引で移し、行がそろったことを確かめてから、ファイルを消す。途中で落ちたら、次に開いたときに
 * 同じところから同じ結果になる。読めないファイルは消さず、名前を変えて残す。
 */
internal class HistoryImport(
    private val directory: File,
    private val recordings: File,
    private val io: CoroutineDispatcher,
    private val epochMs: () -> Long,
) {
    /** [write] は1つの取引で動かし、書けなければ null を返す。 */
    suspend fun run(write: suspend (suspend (HistoryDao) -> Boolean) -> Boolean?) {
        move(RECAPS, OldRecaps.serializer(), write) { dao, old ->
            val recaps = old.recaps.mapNotNull(::read)
            recaps.forEach { dao.add(it) }
            recaps.all { dao.session(it.summary.header.sessionId) != null }
        }
        move(OPEN_SESSION, OldOpenSession.serializer(), write) { dao, old ->
            dao.add(old)
            dao.session(old.sessionId) != null
        }
    }

    private fun read(recap: JsonElement): OldRecap? = try {
        LiveCasterJson.decodeFromJsonElement(OldRecap.serializer(), recap)
    } catch (_: IllegalArgumentException) {
        null
    }

    private suspend fun <T : Any> move(
        name: String,
        serializer: KSerializer<T>,
        write: suspend (suspend (HistoryDao) -> Boolean) -> Boolean?,
        /** 行がそろったら true。 */
        add: suspend (HistoryDao, T) -> Boolean,
    ) {
        val file = JsonFile(File(directory, name), serializer, io)
        when (val content = file.open()) {
            is JsonFile.Content.Read -> if (write { add(it, content.value) } == true) file.delete()
            JsonFile.Content.Absent, JsonFile.Content.Unavailable -> Unit
            JsonFile.Content.Broken -> file.setAside()
        }
    }

    private suspend fun HistoryDao.add(old: OldRecap) {
        val summary = old.summary
        val header = summary.header
        val endedAt = header.startedAtEpochMs + summary.durationMs
        val videoId = old.watchUrl?.let(YouTubeUrl::videoId) ?: old.leftOpenBroadcastId
        val broadcast = videoId?.let { addBroadcast(it, old.title, header.startedAtEpochMs, needsComplete = old.leftOpenBroadcastId != null) }
        val row = row(header.sessionId, header.startedAtEpochMs, SessionState.ENDED, if (videoId == null) Destination.STREAM_KEY else Destination.ACCOUNT).copy(
            broadcastId = broadcast,
            lastAliveAtMs = endedAt,
            endedAtMs = endedAt,
            recordingInterrupted = if (old.recordingInterrupted) 1 else 0,
        ).with(summary)
        if (add(row) == NOT_ADDED) return
        val names = old.recordings.map { File(it).name }.distinct()
        putRecordings(names.mapIndexed { i, name ->
            RecordingRow(name, row.sessionId, i + 1L, RecordingState.READY.name, row.startedAtMs, byteSize = File(recordings, name).length())
        })
        if (broadcast != null) addReactions(row.sessionId, broadcast, old.insights, summary.peakViewers, summary.chatReceived)
    }

    private suspend fun HistoryDao.add(old: OldOpenSession) {
        val broadcast = old.broadcastId?.let { addBroadcast(it, old.title, old.startedAtEpochMs, needsComplete = false) }
        val row = row(old.sessionId, old.startedAtEpochMs, SessionState.LIVE, old.destination).copy(broadcastId = broadcast, orientation = old.orientation.name)
        if (add(row) != NOT_ADDED && broadcast != null) addReactions(row.sessionId, broadcast, old.insights, peakViewers = null, chatReceived = 0)
    }

    /** 向き・選んだ画質・端末の名前は、前の版が残していないことがある。題は、入れたものか読んだものかが分からないので、期限のある枠の方に入れる。 */
    private fun row(id: String, startedAt: Long, state: SessionState, destination: Destination) = SessionRow(
        sessionId = id,
        state = state.name,
        destination = destination.name,
        orientation = Orientation.PORTRAIT.name,
        startedAtMs = startedAt,
        lastAliveAtMs = startedAt,
        deviceModel = "",
        osVersion = "",
        appVersion = "",
        targetResolution = QualityTarget().resolution.name,
        targetFps = QualityTarget().fps.toLong(),
        targetKbps = 0,
    )

    /** 期限の過ぎた枠は移さない。戻り値は、結べる枠の番号。 */
    private suspend fun HistoryDao.addBroadcast(id: String, title: String, startedAt: Long, needsComplete: Boolean): String? {
        if (startedAt + HistoryStore.KEEP_YOUTUBE_MS <= epochMs()) return null
        add(
            BroadcastRow(
                broadcastId = id,
                access = Access.ACCOUNT.name,
                title = title,
                needsComplete = if (needsComplete) 1 else 0,
                savedAtMs = startedAt,
                expiresAtMs = startedAt + HistoryStore.KEEP_YOUTUBE_MS,
            ),
        )
        return id
    }

    /**
     * まとめに残っていた移り変わりを、分ごとの行に戻す。移り変わりが無ければ、最大と合計を最初の分に入れる。
     * 投げ銭は合計しか残っていないので移せない（1件1行の表に、1件ずつの値が要る）。
     */
    private suspend fun HistoryDao.addReactions(session: String, broadcast: String, insights: SessionInsights?, peakViewers: Long?, chatReceived: Long) {
        val rows = HashMap<Long, ReactionRow>()
        fun change(minute: Long, change: (ReactionRow) -> ReactionRow) {
            rows[minute] = change(rows[minute] ?: ReactionRow(session, minute, broadcast))
        }
        insights?.viewers?.forEach { point -> change(point.atMs / MINUTE_MS) { it.copy(viewersMax = point.value) } }
        insights?.chat?.forEach { point -> change(point.atMs / MINUTE_MS) { it.copy(chatCount = point.value) } }
        if (rows.isEmpty() && (peakViewers != null || chatReceived > 0)) change(0) { it.copy(viewersMax = peakViewers, chatCount = chatReceived) }
        insights?.likes?.let { likes -> change(rows.keys.maxOrNull() ?: 0) { it.copy(likesLast = likes) } }
        putReactions(rows.values.toList())
    }

    companion object {
        private const val RECAPS = "recaps.json"
        private const val OPEN_SESSION = "open-session.json"

        /** 読めずに名前を変えたもの。 */
        val UNREADABLE = setOf(RECAPS, OPEN_SESSION).map { it + JsonFile.UNREADABLE }.toSet()
        private const val NOT_ADDED = -1L
        private const val MINUTE_MS = 60_000L
    }
}
