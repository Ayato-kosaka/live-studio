package app.livecaster.core.metrics

import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.io.OutputStream

/** 記録の置き場。1配信1ファイル（`<sessionId>.jsonl`）。途中で落ちた回の記録も、同じように読める。置き場ごとに1つだけ作る。 */
class SessionLogDirectory(
    private val directory: File,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    /** 期限の片づけとログアウトが重なって同じ記録を書き直すと、片方が失敗して記録ごと消える。1つずつ行う。 */
    private val changing = Mutex()

    /** 新しい記録を始める。@param scope [FileSessionLog] を参照 */
    fun create(header: SessionHeader, scope: CoroutineScope): SessionLog =
        FileSessionLog(file(header.sessionId), header, scope, io)

    /** 新しい順。読めないファイルは入れない。 */
    suspend fun list(): List<SessionHeader> = withContext(io) { entries().map { it.first } }

    /** @throws IOException 無い、または読めない。 */
    suspend fun summary(sessionId: String): SessionSummary = withContext(io) { SessionLogFile.summarize(file(sessionId)) }

    /** 終わった回を書き出す。形は [SessionLog.export] と同じ。[out] は閉じない。 */
    suspend fun export(sessionId: String, out: OutputStream) = withContext(io) {
        val source = file(sessionId)
        val summary = SessionLogFile.summarize(source)
        SessionLogFile.export(source, summary.header, summary, out)
    }

    suspend fun delete(sessionId: String) = change { file(sessionId).delete() }

    /** 古い回から消して、[maxSessions] 回・[maxBytes] に収める。いちばん新しい回は、大きくても残す。配信を始める前に呼ぶ。 */
    suspend fun prune(maxSessions: Int = 50, maxBytes: Long = 500_000_000) {
        require(maxSessions >= 1)
        change {
            var bytes = 0L
            entries().forEachIndexed { i, (_, file) ->
                bytes += file.length()
                if (i >= maxSessions || (i > 0 && bytes > maxBytes)) file.delete()
            }
        }
    }

    /**
     * [startedBeforeEpochMs] より前に始まった回から、YouTube から受け取った数を消す（仕様8章）。熱や回線の計測は残す。
     * [startedAfterEpochMs] より後に始まった回からも消す（時計が進んでいたときの回は、いつまでも古くならない）。
     * 書いている途中の回には使わない。
     */
    suspend fun forgetYouTube(startedBeforeEpochMs: Long, startedAfterEpochMs: Long = Long.MAX_VALUE) = change {
        for ((header, file) in entries()) {
            if (header.startedAtEpochMs < startedBeforeEpochMs || header.startedAtEpochMs > startedAfterEpochMs) withoutYouTube(header, file)
        }
        // 頭の行が壊れていて、始まった時刻も中身も分からない回。
        files().filter { it.lastModified() < startedBeforeEpochMs && headerOf(it) == null }.forEach(File::delete)
    }

    /** 1回ぶんだけ消す。 */
    suspend fun forgetYouTube(sessionId: String) = change {
        val file = file(sessionId)
        headerOf(file)?.let { withoutYouTube(it, file) }
    }

    private fun withoutYouTube(header: SessionHeader, file: File) {
        if (header.withoutYouTube) return
        try {
            SessionLogFile.removeYouTube(file)
        } catch (_: IOException) {
            // 書き直す空きが無い。持ち続けるより、その回の記録を手放す。
            file.delete()
        }
    }

    /** 書き直している途中で落ちた残り（YouTube の数が入りうる）を片づけてから、[work] を行う。 */
    private suspend fun change(work: () -> Unit) = changing.withLock {
        withContext(io) {
            directory.listFiles { f -> f.name.endsWith("$SUFFIX.tmp") }.orEmpty().forEach(File::delete)
            work()
        }
    }

    private fun files(): List<File> = directory.listFiles { f -> f.name.endsWith(SUFFIX) }.orEmpty().toList()

    private fun entries(): List<Pair<SessionHeader, File>> =
        files().mapNotNull { file -> headerOf(file)?.let { it to file } }.sortedByDescending { it.first.startedAtEpochMs }

    private fun headerOf(file: File): SessionHeader? = try {
        SessionLogFile.header(file)
    } catch (_: IOException) {
        null
    }

    private fun file(sessionId: String): File {
        require(SESSION_ID.matches(sessionId)) { "記録の番号が正しくない" }
        return File(directory, sessionId + SUFFIX)
    }

    private companion object {
        const val SUFFIX = ".jsonl"

        /** ファイル名にそのまま使うので、置き場の外を指せないようにする。 */
        val SESSION_ID = Regex("[A-Za-z0-9_-]{1,64}")
    }
}
