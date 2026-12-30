package app.livecaster.core.testdata

import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.metrics.InsightsRecorder
import app.livecaster.core.metrics.SessionInsights
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/** `testdata/insights/` の1ファイル。 */
@Serializable
data class InsightsCase(
    val name: String,
    val startedAtEpochMs: Long,
    val steps: List<Step>,
    val expect: JsonObject,
) {
    /** 開始から [atMs] に起きたこと。[times] があれば、[everyMs] ずつ進めてくり返す。 */
    @Serializable
    data class Step(
        val atMs: Long,
        val events: List<ChatEvent> = emptyList(),
        /** この時刻に投稿された、普通のコメントの件数。 */
        val texts: Int = 0,
        val viewers: Long? = null,
        val likes: Long? = null,
        val times: Int = 1,
        val everyMs: Long = 0,
    )

    /** 合わないところ。空なら合格。 */
    fun run(): List<String> {
        val recorder = InsightsRecorder(startedAtEpochMs)
        for (step in steps) {
            repeat(step.times) { i ->
                val now = startedAtEpochMs + step.atMs + i * step.everyMs
                recorder.accept(step.events + List(step.texts) { ChatEvent.Text("t", now, AUTHOR, "見本") }, now)
                recorder.statistics(now, step.viewers, step.likes)
            }
        }
        return Expect.mismatches(expect, TestData.strictJson.encodeToJsonElement(SessionInsights.serializer(), recorder.snapshot()), name)
    }

    companion object {
        private val AUTHOR = ChatAuthor("UC-a", "見本")

        fun all(): List<InsightsCase> = TestData.files("insights").map { TestData.strictJson.decodeFromString(serializer(), it.readText()) }
    }
}
