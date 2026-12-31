package app.livecaster.data

import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.metrics.MeasuredMinute
import app.livecaster.core.metrics.MetricSample
import app.livecaster.core.metrics.MinuteRecorder
import app.livecaster.core.metrics.ReactionRecorder
import app.livecaster.core.metrics.SessionMark
import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.PublicLive
import app.livecaster.data.db.EventRow
import app.livecaster.data.db.HistoryDao
import app.livecaster.data.db.MinuteRow
import app.livecaster.data.db.ReactionRow
import app.livecaster.data.db.RecordingRow
import app.livecaster.data.db.SessionRow
import app.livecaster.store.Recap
import java.io.File
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * 配信1回ぶんの書き込みをためて、まとめて書く（`docs/data/database.md` 6章）。
 *
 * - 渡す関数は、どれもためるだけで待たない。どのスレッドから呼んでもよい
 * - 計測は1分に1回。投げ銭・加入は、届いてから1秒以内に1つの取引で書く
 * - 書けないときは間を延ばして書き直す。たまりすぎたら計測から捨て、投げ銭は残す
 */
class SessionRecorder internal constructor(
    private val store: HistoryStore,
    start: SessionStart,
    private val directory: File,
    private val epochMs: () -> Long,
) {
    /** [isYouTube] は、ログアウトしたら書かずに捨てる。 */
    private class Write(val isYouTube: Boolean, val run: suspend (HistoryDao) -> Unit)

    private val id = start.header.sessionId
    private val startedAt = start.header.startedAtEpochMs
    private val first = SessionRow(
        sessionId = id,
        state = SessionState.LIVE.name,
        destination = start.destination.name,
        titleInput = start.titleInput?.takeIf(String::isNotBlank),
        orientation = start.orientation.name,
        startedAtMs = startedAt,
        lastAliveAtMs = startedAt,
        deviceModel = start.header.deviceModel,
        osVersion = start.header.osVersion,
        appVersion = start.header.appVersion,
        targetResolution = start.target.resolution.name,
        targetFps = start.target.fps.toLong(),
        targetKbps = start.target.videoBitrateKbps.toLong(),
    )

    private val lock = Any()
    private val writes = ArrayDeque<Write>()
    private val minutes = MinuteRecorder()
    private val reactions = ReactionRecorder(startedAt)
    private var broadcastId: String? = null
    private var seq = 0L
    private var recording: RecordingRow? = null
    private var isFinished = false

    /** 配信の行を書けた。 */
    private var isBegun = false
    private val wake = Channel<Unit>(Channel.CONFLATED)
    private val writing = Mutex()

    init {
        start.broadcast?.let(::attach)
    }

    // ---- 端末で測ったもの

    fun sample(sample: MetricSample): Unit = synchronized(lock) {
        val minute = minutes.accept(sample) ?: return
        add { it.putMinutes(listOf(minute.toRow())) }
        wake.trySend(Unit)
    }

    /** 次に計測を書くときに、一緒に書く。 */
    fun mark(mark: SessionMark): Unit = synchronized(lock) {
        val clean = mark.forRecord()
        val row = EventRow(id, seq++, clean.atMs.coerceAtLeast(0), clean.kind.name, clean.detail)
        add { it.addEvents(listOf(row)) }
    }

    /** 書いている録画。毎秒呼んでよく、ファイルが替わったときだけ書く。 */
    fun recording(fileName: String, part: Int, startedAtEpochMs: Long): Unit = synchronized(lock) {
        if (recording?.fileName == fileName) return
        val row = RecordingRow(fileName, id, part.toLong(), RecordingState.WRITING.name, startedAtEpochMs)
        recording = row
        add { it.putRecordings(listOf(row)) }
        wake.trySend(Unit)
    }

    /** 閉じ終えて、再生できる録画。 */
    fun recorded(files: List<File>): Unit = synchronized(lock) {
        recording = null
        add { dao ->
            val known = dao.recordingsOf(id).associateBy { it.fileName }
            var part = known.values.maxOfOrNull { it.part } ?: 0
            dao.putRecordings(files.map { file ->
                val row = known[file.name] ?: RecordingRow(file.name, id, ++part, RecordingState.READY.name, startedAt)
                row.copy(state = RecordingState.READY.name, byteSize = file.length(), durationMs = (file.lastModified() - row.startedAtMs).takeIf { it > 0 && row.fileName in known })
            })
        }
        wake.trySend(Unit)
    }

    // ---- YouTube から得たもの

    /** 公開の配信を、URL から読み始めた（F-35）。この回の枠ではないので、回とは結ばない。 */
    fun watch(live: PublicLive): Unit = synchronized(lock) {
        val row = live.toRow(epochMs())
        broadcastId = live.videoId
        add(isYouTube = true) { it.add(row) }
    }

    private fun attach(broadcast: Broadcast) {
        broadcastId = broadcast.id
        add(isYouTube = true) {
            it.add(broadcast.toRow(epochMs()))
            it.own(broadcast.id)
            it.attach(id, broadcast.id)
        }
        broadcast(broadcast)
    }

    /** 枠を取り直した。 */
    fun broadcast(broadcast: Broadcast): Unit = synchronized(lock) {
        if (broadcast.id != broadcastId) return
        add(isYouTube = true) { it.refresh(broadcast.id, broadcast.title, broadcast.privacy.name, broadcast.scheduledStartMs, broadcast.actualStartMs) }
    }

    /** 利用者が、配信中に題を直した。 */
    fun title(input: String): Unit = synchronized(lock) { add { it.setTitle(id, input) } }

    fun statistics(viewers: Long?, likes: Long?): Unit = synchronized(lock) { if (broadcastId != null) reactions.statistics(epochMs(), viewers, likes) }

    /** 重複を除いた後のコメント。普通のコメントは件数だけを数える。 */
    fun chat(events: List<ChatEvent>): Unit = synchronized(lock) {
        val broadcast = broadcastId ?: return
        reactions.accept(events, epochMs())
        var urgent = false
        for (event in events) {
            when (event) {
                is ChatEvent.Support -> {
                    val row = event.toRow(id, broadcast) ?: continue
                    urgent = true
                    addSupport(broadcast) { if (it.add(row) == NOT_ADDED && row.comboCount != null) it.raiseCombo(row.supportId, row.comboCount) }
                }
                is ChatEvent.Deleted -> {
                    urgent = true
                    addSupport(broadcast) { it.removeSupport(event.id, event.publishedAtMs) }
                }
                is ChatEvent.UserBanned -> {
                    urgent = true
                    addSupport(broadcast) { it.removeSupportBy(broadcast, event.bannedChannelId, event.publishedAtMs) }
                }
                else -> Unit
            }
        }
        if (urgent) wake.trySend(Unit)
    }

    /** 知らせる順番が来た（鳴らし始める・この場面では鳴らさない）。落ちて開き直しても、もう鳴らさない。 */
    fun alerted(event: ChatEvent.Support): Unit = synchronized(lock) {
        // 贈られた側は、合計にも一覧にも別に数えないので、行が無い。
        if (event is ChatEvent.MembershipGiftReceived) return
        val combo = (event as? ChatEvent.Gift)?.comboCount ?: 0
        add(isYouTube = true) { it.setAlerted(event.id, combo.toLong()) }
        wake.trySend(Unit)
    }

    /** ログアウトした。まだ書いていないものを捨て、このあとも書かない。 */
    suspend fun forgetYouTube() = writing.withLock {
        synchronized(lock) {
            broadcastId = null
            reactions.takeChanged()
            writes.removeAll { it.isYouTube }
        }
    }

    // ---- 書く

    /** 配信のあいだ動かしておく。 */
    suspend fun run() {
        // 始めた印は、すぐ書く。
        wake.trySend(Unit)
        flush()
        for (signal in wake) {
            // このあいだに届いた分も、同じ取引にまとめる。
            delay(GATHER_MS)
            var pause = GATHER_MS
            while (!flush()) {
                pause = (pause * 2).coerceAtMost(MAX_PAUSE_MS)
                delay(pause)
            }
        }
    }

    /** ためた分を書く。書けなければ、残したまま false。 */
    suspend fun flush(): Boolean = writing.withLock {
        val batch = synchronized(lock) {
            if (isFinished) return true
            addReactions()
            writes.toList()
        }
        if (batch.isEmpty() && isBegun) return true
        val now = epochMs()
        val done = store.use { dao ->
            dao.write(batch)
            dao.alive(id, now)
        } != null
        if (done) {
            isBegun = true
            synchronized(lock) { writes.removeAll(batch.toSet()) }
        }
        done
    }

    private suspend fun HistoryDao.write(batch: List<Write>) {
        add(first)
        batch.forEach { it.run(this) }
    }

    /** 終わった。残りとまとめを書く。まだ書けないときは、書けるようになるまで [HistoryStore] が持つ。 */
    suspend fun finish(recap: Recap) = writing.withLock {
        val batch = synchronized(lock) {
            minutes.finish()?.let { minute -> add { it.putMinutes(listOf(minute.toRow())) } }
            addReactions()
            isFinished = true
            writes.toList().also { writes.clear() }
        }
        val now = epochMs()
        store.finish(recap) { dao, withYouTube ->
            dao.write(if (withYouTube) batch else batch.filterNot { it.isYouTube })
            val row = dao.session(id) ?: return@finish
            dao.putRecordings(dao.recordingsOf(id).filter { it.state == RecordingState.WRITING.name }.map { it.copy(state = RecordingState.BROKEN.name) })
            dao.put(
                row.with(recap.summary).copy(
                    state = SessionState.ENDED.name,
                    lastAliveAtMs = now,
                    endedAtMs = now,
                    recordingInterrupted = if (recap.recordingInterrupted) 1 else 0,
                ),
            )
            if (withYouTube) recap.leftOpenBroadcastId?.let { dao.setNeedsComplete(it, 1) }
        }
    }

    /** 見返すところがなく、記録を残さずにやめた配信。 */
    suspend fun discard() = writing.withLock {
        synchronized(lock) {
            isFinished = true
            writes.clear()
        }
        store.remove(id)
    }

    private fun addReactions() {
        val broadcast = broadcastId ?: return
        val rows = reactions.takeChanged().map { ReactionRow(id, it.index.toLong(), broadcast, it.viewersMax, it.likesLast, it.chatCount) }
        if (rows.isNotEmpty()) addSupport(broadcast) { it.putReactions(rows) }
    }

    /** 枠の行がもう無ければ書かない（書いても、結ぶ先が無くて失敗する）。 */
    private fun addSupport(broadcast: String, run: suspend (HistoryDao) -> Unit) =
        add(isYouTube = true) { if (it.broadcast(broadcast) != null) run(it) }

    private fun add(isYouTube: Boolean = false, run: suspend (HistoryDao) -> Unit) {
        if (isFinished) return
        writes += Write(isYouTube, run)
        if (writes.size <= MAX_WAITING) return
        // 計測から捨てる。投げ銭だけでいっぱいなら、古い方から。
        val oldest = writes.indexOfFirst { !it.isYouTube }
        writes.removeAt(if (oldest >= 0) oldest else 0)
    }

    private fun MeasuredMinute.toRow() = MinuteRow(
        sessionId = id,
        minuteIndex = index.toLong(),
        sampleCount = sampleCount.toLong(),
        connectedSec = connectedSec.toLong(),
        averageKbps = averageKbps.toLong(),
        averageFps = averageFps,
        maxQueuedMs = maxQueuedMs,
        droppedByEncoder = droppedByEncoder,
        droppedByNetwork = droppedByNetwork,
        resolution = resolution.name,
        targetFps = targetFps.toLong(),
        thermalLevel = thermalLevel.name,
        maxBatteryC = maxBatteryC?.toDouble(),
        batteryPercent = batteryPercent?.toLong(),
        averageCpuPercent = averageCpuPercent,
        maxMemoryMb = maxMemoryMb?.toLong(),
        networkKind = network?.name,
    )

    private companion object {
        const val NOT_ADDED = -1L
        const val GATHER_MS = 1_000L
        const val MAX_PAUSE_MS = 60_000L

        /** 1件はおよそ数百バイト。書けないまま何時間続いても、数MBで止まる。 */
        const val MAX_WAITING = 20_000
    }
}
