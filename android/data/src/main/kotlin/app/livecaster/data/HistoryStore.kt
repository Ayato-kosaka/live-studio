package app.livecaster.data

import android.content.Context
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.chat.EarlierSupport
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.metrics.InsightsRecorder
import app.livecaster.core.metrics.ReactionMinute
import app.livecaster.core.metrics.SessionHeader
import app.livecaster.core.metrics.SessionSummary
import app.livecaster.core.scene.Orientation
import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.MyChannel
import app.livecaster.core.youtube.PublicLive
import app.livecaster.data.db.BroadcastRow
import app.livecaster.data.db.ChannelRow
import app.livecaster.data.db.HistoryDao
import app.livecaster.data.db.LocalDatabase
import app.livecaster.data.db.RecordingRow
import app.livecaster.data.db.SessionRow
import app.livecaster.store.Destination
import app.livecaster.store.OpenSession
import app.livecaster.store.Recap
import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext

/** 端末の中の保存で、利用者に1回だけ知らせること。どれでも、配信は続く。 */
enum class StoreProblem {
    /** 空き容量が無いなどで書けない。 */
    NOT_SAVING,

    /** 壊れていたので、退避して新しく作った。 */
    REPLACED,

    /** 新しい版のアプリが作ったもの。開かず、消しもしない。 */
    NEWER,
}

internal enum class SessionState { LIVE, ENDED, INTERRUPTED }

internal enum class RecordingState { WRITING, READY, BROKEN }

/** 枠を読んだ方法。[API_KEY] は、ログインなしで公開の配信を読んだもの（F-35）。 */
internal enum class Access { ACCOUNT, API_KEY }

/** 配信を始めたときに書くこと。 */
class SessionStart(
    val header: SessionHeader,
    val destination: Destination,
    val orientation: Orientation,
    val target: QualityTarget,
    /** 利用者がこのアプリで入れた題。YouTube から読んだ題は入れない（消す期限が違うため）。 */
    val titleInput: String?,
    val broadcast: Broadcast?,
)

/** 同じ枠の、前の回までの投げ銭・加入。 */
class EarlierLive(
    val support: EarlierSupport = EarlierSupport(),
    /** まだ知らせる順番の来ていなかった分。古い順。 */
    val waiting: List<ChatEvent.Support> = emptyList(),
)

/**
 * 配信の記録（`history.db`）。まとめ・計測・録画の一覧と、YouTube から得た値（期限つき）を持つ。
 *
 * - 書く係は1本。どの関数も [LocalDatabase] を通って1つずつ、[io] で動く。映像・音のスレッドからは呼ばない
 * - 書けない・壊れているときも、例外を出さない。[problems] で知らせ、まとめはメモリの一覧に残す
 * - YouTube から得た値は、枠の行を消せば続けて消える。期限の片づけ [tidy] は、配信中に呼ばない
 */
class HistoryStore(
    private val context: Context,
    private val directory: File,
    /** 録画の置き場。データベースには名前だけを書く。 */
    private val recordings: File,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    private val epochMs: () -> Long = System::currentTimeMillis,
) {
    private val file = File(directory, "history.db")

    /** 消すと決めた印。消し終える前に落ちても、次に開いたときに必ず消す。空きが無くても残せるように、中身を持たない。 */
    private val forgetting = File(directory, "history.db.forget")
    private val forgettingAll = File(directory, "history.db.forget-all")
    private val database = LocalDatabase(file, io, { openHistory(context, it, io) }) { opened ->
        // 先に取り込む。あとにすると、消したものが前の版のファイルから戻る。
        HistoryImport(directory, recordings, io, epochMs).run { block -> transaction(opened) { block(it.dao()) } }
        val all = mustForget()
        if (all != null && transaction(opened) { it.dao().forget(all) } != null) forgotten()
    }

    /** 消し残しているもの。true なら、ログインなしで読んだ分も。無ければ null。 */
    private fun mustForget(): Boolean? = if (forgettingAll.exists()) true else if (forgetting.exists()) false else null

    private fun forgotten() {
        forgetting.delete()
        forgettingAll.delete()
    }

    private val items = MutableStateFlow<List<Recap>>(emptyList())

    /** 新しい順。 */
    val recaps: StateFlow<List<Recap>> = items.asStateFlow()

    val problems: StateFlow<Set<StoreProblem>> get() = database.problems

    /** 書けなかったまとめ。アプリを閉じるまでは見られて、書けるようになったら書く。 */
    private val unsaved = ConcurrentHashMap<String, Unsaved>()

    /** [write] に false を渡すと、YouTube から得たものを除いて書く。 */
    private class Unsaved(val recap: Recap, val write: suspend (HistoryDao, withYouTube: Boolean) -> Unit, val withYouTube: Boolean = true)

    // ---- 起動と片づけ

    /** 期限の過ぎたものを消してから、一覧を出す。初めてなら、前の版のファイルも取り込む。配信中は呼ばない。 */
    suspend fun tidy() {
        // 空きが無くて消せなかった分。
        withContext(io) { mustForget() }?.let { forget(it) }
        val now = epochMs()
        use { dao ->
            // 端末の時計が先に進んでいたときに保存した枠は、いつまでも期限が来ない。
            dao.deleteExpired(now, future = now + CLOCK_SLACK_MS)
            dao.deleteUnverifiedChannels(now - KEEP_YOUTUBE_MS, future = now + CLOCK_SLACK_MS)
            dao.deleteMinutesBefore(now - KEEP_MEASURED_MS)
            dao.deleteEventsBefore(now - KEEP_MEASURED_MS)
        }
        // 時計が進んでいるあいだに退けたものは、戻すと、いつまでも古くならない。
        withContext(io) { asides().filter { it.lastModified() !in now - KEEP_ASIDE_MS + 1..now + CLOCK_SLACK_MS }.forEach(File::delete) }
        database.emptyLog()
        publish()
    }

    /** ログアウトした・許可を取り消した。このアカウントで得たものを、すぐ全部消す。消せなければ false。 */
    suspend fun forgetAccount(): Boolean = forget(asked = false)

    /** YouTube から得たものを、ログインなしで読んだ分も含めて全部消す。 */
    suspend fun forgetYouTube(): Boolean = forget(asked = true)

    private suspend fun forget(asked: Boolean): Boolean {
        // 前に消し残した「ログインなしで読んだ分も」を、あとからのログアウトで弱めない。
        val all = asked || withContext(io) { mustForget() } == true
        withContext(io) {
            try {
                directory.mkdirs()
                (if (all) forgettingAll else forgetting).createNewFile()
            } catch (_: IOException) {
                // 印を残せないだけで、消すのは試す。
            }
            // 壊れて退避したものにも、名前と本文が残っている。
            asides().forEach(File::delete)
        }
        // まだ書けていない分も、あとで書くときに戻さない。
        unsaved.keys.toList().forEach { id -> unsaved.computeIfPresent(id) { _, old -> Unsaved(old.recap.withoutYouTube(), old.write, withYouTube = false) } }
        val done = use { dao -> dao.forget(all) } != null
        // 印は最後に外す。控えを空にする前に落ちても、次に開いたときに空にする。
        database.emptyLog()
        if (done) withContext(io) { forgotten() }
        publish()
        return done
    }

    private suspend fun HistoryDao.forget(all: Boolean) {
        deleteChannels()
        if (all) deleteBroadcasts() else deleteAccountBroadcasts()
    }

    /** ログインしているチャンネルを確かめた。前と違えば、前のチャンネルから得たものを消す。 */
    suspend fun channelVerified(channel: MyChannel) {
        use { dao ->
            dao.deleteOtherChannels(channel.id)
            dao.put(ChannelRow(channel.id, channel.title, channel.avatarUrl, isCurrent = 1, verifiedAtMs = epochMs()))
            dao.adopt(channel.id)
        }
        publish()
    }

    /** アカウントを選び直した。だれのものか分からないままの枠を、次のチャンネルのものにしない。 */
    suspend fun accountChanged() {
        use { it.deleteUnowned() }
        publish()
    }

    /** ログインしていたときに得たものが残っているか。ログインしていないのに残っていれば、消し忘れ。 */
    suspend fun hasAccountData(): Boolean = use { dao -> dao.currentChannel() != null || dao.broadcasts().any { it.access == Access.ACCOUNT.name } } == true

    // ---- 配信

    /** 配信を始めた。書くのは [SessionRecorder.run] から。 */
    fun begin(start: SessionStart): SessionRecorder = SessionRecorder(this, start, recordings, epochMs)

    /** 途中で落ちた配信。いちばん新しい1つだけを返し、ほかは落ちたものとして閉じる。配信中には呼ばない。 */
    suspend fun interrupted(): OpenSession? = use { dao ->
        val open = dao.live()
        open.drop(1).forEach { dao.put(it.interrupted()) }
        val row = open.firstOrNull() ?: return@use Found(null)
        val broadcast = row.broadcastId?.let { dao.broadcast(it) }?.takeIf { it.isCurrent() }
        val destination = Destination.entries.firstOrNull { it.name == row.destination } ?: return@use Found(null)
        Found(
            OpenSession(
                sessionId = row.sessionId,
                startedAtEpochMs = row.startedAtMs,
                destination = destination,
                orientation = Orientation.entries.firstOrNull { it.name == row.orientation } ?: Orientation.PORTRAIT,
                broadcastId = broadcast?.broadcastId,
                title = broadcast?.title ?: row.titleInput.orEmpty(),
            ),
        )
    }?.value

    private class Found<T>(val value: T?)

    /** 長さは、最後に動いていた時刻まで。 */
    private fun SessionRow.interrupted() = copy(state = SessionState.INTERRUPTED.name, durationMs = (lastAliveAtMs - startedAtMs).coerceAtLeast(0))

    /**
     * 落ちた配信を、まとめにして残す。[summary] は計測のファイルから数え直したもの。無ければ、最後に動いていた時刻までを長さにする。
     * [files] は、そのあいだに撮れていた録画。
     */
    suspend fun closeInterrupted(sessionId: String, summary: SessionSummary?, files: List<File>) {
        use { dao ->
            val row = dao.session(sessionId) ?: return@use
            val known = dao.recordingsOf(sessionId)
            val rows = known.map { it.settled() } + files.filter { file -> known.none { it.fileName == file.name } }.mapIndexed { i, file ->
                RecordingRow(file.name, sessionId, known.size + i + 1L, RecordingState.READY.name, row.startedAtMs, byteSize = file.length())
            }
            dao.putRecordings(rows)
            dao.put(
                row.interrupted().let { if (summary == null) it else it.with(summary) }.copy(recordingInterrupted = if (rows.isEmpty()) 0 else 1),
            )
        }
        publish()
    }

    /** 書いている途中だった録画。閉じ終えた名前のファイルがあるものだけが、再生できる。 */
    private fun RecordingRow.settled(): RecordingRow {
        if (state != RecordingState.WRITING.name) return this
        val written = File(recordings, fileName).takeIf(File::isFile) ?: return copy(state = RecordingState.BROKEN.name)
        return copy(state = RecordingState.READY.name, byteSize = written.length(), durationMs = (written.lastModified() - startedAtMs).takeIf { it > 0 })
    }

    /** 枠 [broadcastId] で、ここまでに受け取った投げ銭。コメントを読み始める前に呼ぶ。 */
    suspend fun earlier(broadcastId: String): EarlierLive = use { dao ->
        val rows = if (dao.broadcast(broadcastId)?.isCurrent() == true) dao.supportIn(broadcastId) else emptyList()
        EarlierLive(
            support = EarlierSupport(rows.mapNotNull { it.toEvent() }, rows.filter { it.removedAtMs != null }.mapTo(HashSet()) { it.supportId }),
            waiting = rows.filter { it.alerted == 0L && it.removedAtMs == null }.mapNotNull { it.toEvent() },
        )
    } ?: EarlierLive()

    /** 消すのが間に合っていなくても、期限を過ぎたものは読まない。 */
    private fun BroadcastRow.isCurrent() = expiresAtMs > epochMs()

    // ---- まとめ

    /** 終えるときに閉じられなかった枠を、閉じた。 */
    suspend fun completed(broadcastId: String) {
        unsaved.keys.toList().forEach { id -> unsaved.computeIfPresent(id) { _, old -> Unsaved(old.recap.copy(leftOpenBroadcastId = null), old.write, old.withYouTube) } }
        use { it.setNeedsComplete(broadcastId, 0) }
        publish()
    }

    /** まとめを1つ消す。録画のファイルは、呼ぶ側が先に消す。 */
    suspend fun remove(sessionId: String) {
        unsaved.remove(sessionId)
        use { dao ->
            dao.deleteRecordings(sessionId)
            dao.deleteSession(sessionId)
            dao.deleteUnusedBroadcasts()
        }
        publish()
    }

    suspend fun savedToGallery(files: List<File>) {
        use { it.savedToGallery(files.map(File::getName), epochMs()) }
    }

    /** 試験で、アプリが落ちたことにする。 */
    internal suspend fun close() = database.close()

    // ---- ここから下は、書く係の中だけ

    /** 終わった回を書く。書けなければ一覧にだけ残し、次に書けるときに書く。 */
    internal suspend fun finish(recap: Recap, write: suspend (HistoryDao, withYouTube: Boolean) -> Unit) {
        if (use { write(it, true) } == null) unsaved[recap.id] = Unsaved(recap, write)
        publish()
    }

    /** 前に書けなかったまとめを先に書いてから、1つの取引で読み書きする。できなければ null で、何も変わっていない。 */
    internal suspend fun <R : Any> use(block: suspend (HistoryDao) -> R): R? {
        for (waiting in unsaved.values.toList()) {
            database.use { waiting.write(it.dao(), waiting.withYouTube) } ?: break
            unsaved.remove(waiting.recap.id, waiting)
        }
        return database.use { block(it.dao()) }
    }

    /** 読めずに退けたもの。中には名前と本文が残っていて、期限を1件ずつ見られない。 */
    private fun asides(): List<File> =
        directory.listFiles().orEmpty().filter { it.name.startsWith("${file.name}.broken-") || it.name in HistoryImport.UNREADABLE }

    private suspend fun publish() {
        // 消せなかったものは、残っていても見せない。
        val isHidden = withContext(io) { mustForget() } != null
        val saved = use { dao ->
            val broadcasts = dao.broadcasts().filter { it.isCurrent() }.associateBy { it.broadcastId }
            val files = dao.recordings().groupBy { it.sessionId }
            dao.finished().map { row -> dao.recap(row, broadcasts, files[row.sessionId].orEmpty()) }
        } ?: items.value.filterNot { unsaved.containsKey(it.id) }
        items.value = (saved.map { if (isHidden) it.withoutYouTube() else it } + unsaved.values.map { it.recap }).sortedByDescending { it.summary.header.startedAtEpochMs }
    }

    private suspend fun HistoryDao.recap(row: SessionRow, broadcasts: Map<String, BroadcastRow>, files: List<RecordingRow>): Recap {
        val insights = InsightsRecorder(row.startedAtMs)
        val reactions = reactions(row.sessionId).filter { it.broadcastId in broadcasts }
        reactions.forEach { insights.restore(ReactionMinute(it.minuteIndex.toInt(), it.viewersMax, it.likesLast, it.chatCount)) }
        supportOf(row.sessionId).filter { it.broadcastId in broadcasts }.forEach { support -> support.toEvent()?.let(insights::restore) }
        // 公開の配信のコメントだけを読んだ回は、枠と結んでいない。
        val broadcast = (row.broadcastId ?: reactions.lastOrNull()?.broadcastId)?.let(broadcasts::get)
        val playable = files.filter { it.state == RecordingState.READY.name }
        return Recap(
            summary = row.summary().copy(peakViewers = reactions.mapNotNull { it.viewersMax }.maxOrNull(), chatReceived = reactions.sumOf { it.chatCount }),
            title = broadcast?.title ?: row.titleInput.orEmpty(),
            watchUrl = broadcast?.let { "https://www.youtube.com/watch?v=${it.broadcastId}" },
            recordings = playable.map { File(recordings, it.fileName).path },
            recordingInterrupted = row.recordingInterrupted != 0L,
            leftOpenBroadcastId = broadcast?.broadcastId?.takeIf { broadcast.needsComplete != 0L },
            insights = insights.snapshot().takeUnless { it.isEmpty },
        )
    }

    companion object {
        private const val DAY_MS = 24 * 60 * 60_000L

        /** YouTube API の決まり（30日）より短く持つ。裏の処理が1日遅れても、超えないように。 */
        const val KEEP_YOUTUBE_MS = 28 * DAY_MS

        /** これより先の時刻が付いたものは、時計が進んでいたあいだに保存したもの。戻すといつまでも古くならないので、期限が来たものと同じに扱う。 */
        const val CLOCK_SLACK_MS = DAY_MS

        /** 1分ごとの計測と出来事。まとめの数字は残る。 */
        const val KEEP_MEASURED_MS = 365 * DAY_MS

        /** 読めずに退けたファイル。直す見込みは無いので、長くは置かない。 */
        private const val KEEP_ASIDE_MS = DAY_MS
    }
}

internal fun SessionRow.with(summary: SessionSummary): SessionRow = copy(
    durationMs = summary.durationMs,
    // 前の版から取り込んだ行には、機種が入っていない。
    deviceModel = deviceModel.ifEmpty { summary.header.deviceModel },
    osVersion = osVersion.ifEmpty { summary.header.osVersion },
    appVersion = appVersion.ifEmpty { summary.header.appVersion },
    sampleCount = summary.sampleCount,
    averageKbps = summary.averageKbps.toLong(),
    averageFps = summary.averageFps.toDouble(),
    disconnects = summary.disconnects.toLong(),
    disconnectedMs = summary.disconnectedMs,
    droppedByEncoder = summary.droppedByEncoder,
    droppedByNetwork = summary.droppedByNetwork,
    maxBatteryC = summary.maxBatteryC?.toDouble(),
    batteryPercentUsed = summary.batteryPercentUsed?.toLong(),
    severeMs = summary.severeMs,
)

/** YouTube から得た数は、入れない。 */
private fun SessionRow.summary() = SessionSummary(
    header = SessionHeader(sessionId = sessionId, startedAtEpochMs = startedAtMs, deviceModel = deviceModel, osVersion = osVersion, appVersion = appVersion),
    durationMs = durationMs,
    sampleCount = sampleCount,
    averageKbps = averageKbps.toInt(),
    averageFps = averageFps.toFloat(),
    disconnects = disconnects.toInt(),
    disconnectedMs = disconnectedMs,
    droppedByEncoder = droppedByEncoder,
    droppedByNetwork = droppedByNetwork,
    maxBatteryC = maxBatteryC?.toFloat(),
    batteryPercentUsed = batteryPercentUsed?.toInt(),
    severeMs = severeMs,
)

internal fun Broadcast.toRow(now: Long) = BroadcastRow(
    broadcastId = id,
    access = Access.ACCOUNT.name,
    title = title,
    privacy = privacy.name,
    scheduledStartMs = scheduledStartMs,
    actualStartMs = actualStartMs,
    savedAtMs = now,
    expiresAtMs = now + HistoryStore.KEEP_YOUTUBE_MS,
)

internal fun PublicLive.toRow(now: Long) = BroadcastRow(
    broadcastId = videoId,
    access = Access.API_KEY.name,
    title = title,
    savedAtMs = now,
    expiresAtMs = now + HistoryStore.KEEP_YOUTUBE_MS,
)
