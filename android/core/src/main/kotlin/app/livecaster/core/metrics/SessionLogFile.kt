package app.livecaster.core.metrics

import app.livecaster.core.LiveCasterJson
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * 記録のファイル（JSON Lines）の読み書きの形。1行目が [SessionHeader]。
 *
 * どの読み方も1行ずつ進み、全部をメモリに持たない。壊れた行（落ちたときに途中で切れた最後の行など）は、その行だけ捨てる。
 */
internal object SessionLogFile {
    fun encode(record: LogRecord): String = LiveCasterJson.encodeToString(LogRecord.serializer(), record)

    /** @throws IOException 読めない、または1行目が [SessionHeader] でない。 */
    fun header(file: File): SessionHeader = file.bufferedReader().use { reader ->
        reader.readLine()?.let(::decode) as? SessionHeader ?: throw IOException("記録の1行目が読めない")
    }

    fun summarize(file: File): SessionSummary {
        val accumulator = SummaryAccumulator(header(file))
        forEachRecord(file) { _, record -> accumulator.add(record) }
        return accumulator.summary()
    }

    fun export(file: File, header: SessionHeader, summary: SessionSummary, out: OutputStream) {
        val writer = out.bufferedWriter()
        writer.write("""{"header":""")
        writer.write(LiveCasterJson.encodeToString(SessionHeader.serializer(), header))
        writer.write(""","summary":""")
        writer.write(LiveCasterJson.encodeToString(SessionSummary.serializer(), summary))
        writer.write(""","records":[""")
        var first = true
        if (file.exists()) {
            forEachRecord(file) { line, record ->
                if (record !is SessionHeader) {
                    if (!first) writer.write(",")
                    writer.write("\n")
                    writer.write(line)
                    first = false
                }
            }
        }
        writer.write("\n]}\n")
        // out は呼ぶ側のものなので閉じない。
        writer.flush()
    }

    /** YouTube から受け取った数を除いて書き直す。途中で失敗したら、元のまま残る。 */
    fun removeYouTube(file: File) {
        val rewritten = File(file.path + ".tmp")
        try {
            rewritten.bufferedWriter().use { writer ->
                forEachRecord(file) { line, record ->
                    writer.write(
                        when (record) {
                            is SessionHeader -> encode(record.copy(withoutYouTube = true))
                            is MetricSample -> encode(record.copy(viewers = null, chatReceived = 0))
                            is SessionMark -> line
                        },
                    )
                    writer.write("\n")
                }
            }
            Files.move(rewritten.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        } finally {
            rewritten.delete()
        }
    }

    private inline fun forEachRecord(file: File, action: (line: String, record: LogRecord) -> Unit) {
        file.bufferedReader().use { reader ->
            while (true) {
                val line = reader.readLine() ?: break
                val record = decode(line) ?: continue
                action(line, record)
            }
        }
    }

    private fun decode(line: String): LogRecord? = try {
        LiveCasterJson.decodeFromString(LogRecord.serializer(), line)
    } catch (_: IllegalArgumentException) {
        null
    }
}
