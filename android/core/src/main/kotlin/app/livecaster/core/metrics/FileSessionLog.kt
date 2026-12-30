package app.livecaster.core.metrics

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.BufferedWriter
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.nio.file.Files
import java.nio.file.StandardOpenOption

/**
 * [SessionLog] のファイル版。書くのは裏の1本だけで、[append]・[mark] は列に入れてすぐ返る。
 *
 * まとめは受け取った時点で数えるので、書けなくなっても、まとめ画面の数字は最後まで正しい。
 *
 * @param scope 配信の間じゅう生きているもの（画面ではなく、前面サービスのもの）
 */
class FileSessionLog(
    private val file: File,
    override val header: SessionHeader,
    scope: CoroutineScope,
    private val io: CoroutineDispatcher = Dispatchers.IO,
    /** 書き終わりを待てる行数。1秒に1行なので、既定なら保存先が10分ほど止まっても取りこぼさない。 */
    capacity: Int = 600,
) : SessionLog {
    private sealed interface Request {
        class Write(val record: LogRecord) : Request

        /** ここまでの行を書き終えたら知らせる。 */
        class Flushed(val done: CompletableDeferred<Unit>) : Request
    }

    private val lock = Any()
    private val accumulator = SummaryAccumulator(header)
    private var finished = false
    private val requests = Channel<Request>(capacity)

    @Volatile
    override var isHealthy: Boolean = true
        private set

    /** 書く側だけが触る。1度失敗したら、途中が抜けた記録にならないよう、もう書かない。 */
    private var isWritable = true

    init {
        requests.trySend(Request.Write(header))
    }

    private val writing = scope.launch(io) { writeAll() }

    override fun append(sample: MetricSample) = accept(sample.finite())

    override fun mark(mark: SessionMark) =
        accept(mark.copy(detail = mark.detail.replace(URL, "***").take(MAX_DETAIL_CHARS)))

    override suspend fun summary(): SessionSummary = synchronized(lock) { accumulator.summary() }

    override suspend fun finish(): SessionSummary {
        synchronized(lock) {
            finished = true
            requests.close()
        }
        writing.join()
        return summary()
    }

    override suspend fun export(out: OutputStream) {
        val done = CompletableDeferred<Unit>()
        // 閉じたあとなら、残りを書き終えるのを待つ。書く側が止まっていても、書けた分までは出せる。
        val sent = requests.trySend(Request.Flushed(done))
        if (sent.isSuccess) {
            val handle = writing.invokeOnCompletion { done.complete(Unit) }
            done.await()
            handle.dispose()
        } else if (sent.isClosed) {
            writing.join()
        }
        val now = summary()
        withContext(io) { SessionLogFile.export(file, header, now, out) }
    }

    private fun accept(record: LogRecord) {
        synchronized(lock) {
            if (finished) return
            accumulator.add(record)
            // 列があふれるのは、保存先が長く止まったとき。待つと配信に響くので、その行はあきらめる。
            if (requests.trySend(Request.Write(record)).isFailure) isHealthy = false
        }
    }

    private suspend fun writeAll() {
        var writer: BufferedWriter? = null
        try {
            for (request in requests) {
                when (request) {
                    is Request.Flushed -> request.done.complete(Unit)
                    is Request.Write -> if (isWritable) {
                        try {
                            val target = writer ?: open().also { writer = it }
                            target.write(SessionLogFile.encode(request.record))
                            target.write("\n")
                            // 1行ごとに OS へ渡す。アプリだけが落ちたときは、ここまでの行が残る。
                            target.flush()
                        } catch (_: IOException) {
                            isWritable = false
                            isHealthy = false
                        }
                    }
                }
            }
        } finally {
            try {
                writer?.close()
            } catch (_: IOException) {
                isHealthy = false
            }
        }
    }

    private fun open(): BufferedWriter {
        Files.createDirectories(file.absoluteFile.parentFile.toPath())
        // 前の配信の記録と番号が重なっても、上書きして消さない。
        return Files.newBufferedWriter(file.toPath(), StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE)
    }

    /** JSON は NaN・無限大を書けない。測れなかった値として扱う。 */
    private fun MetricSample.finite(): MetricSample = copy(
        encodedFps = encodedFps.takeIf { it.isFinite() } ?: 0f,
        headroom = headroom?.takeIf { it.isFinite() },
        batteryC = batteryC?.takeIf { it.isFinite() },
        cpuPercent = cpuPercent?.takeIf { it.isFinite() },
    )

    private companion object {
        const val MAX_DETAIL_CHARS = 80

        /** 記録は書き出して人に見せるもの。例外の文などに混ざった URL（鍵が入っていることがある）を残さない。 */
        val URL = Regex("""\S*://\S*""")
    }
}
