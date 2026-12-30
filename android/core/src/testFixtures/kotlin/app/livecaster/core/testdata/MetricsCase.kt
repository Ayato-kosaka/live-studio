package app.livecaster.core.testdata

import app.livecaster.core.metrics.LogRecord
import app.livecaster.core.metrics.SessionHeader
import app.livecaster.core.metrics.SessionSummary
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/** `testdata/metrics/` の1ファイル。[records] を順に数えて、まとめを [expect] と比べる。 */
@Serializable
data class MetricsCase(
    val name: String,
    val header: SessionHeader,
    val records: List<LogRecord>,
    val expect: JsonObject,
) {
    /** 合わないところ。空なら合格。 */
    fun run(summarize: (SessionHeader, List<LogRecord>) -> SessionSummary): List<String> {
        val summary = summarize(header, records)
        return Expect.mismatches(expect, TestData.strictJson.encodeToJsonElement(SessionSummary.serializer(), summary), name)
    }

    companion object {
        fun all(): List<MetricsCase> = TestData.files("metrics").map {
            TestData.strictJson.decodeFromString(serializer(), it.readText())
        }
    }
}
