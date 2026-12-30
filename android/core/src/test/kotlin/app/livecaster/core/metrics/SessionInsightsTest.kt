package app.livecaster.core.metrics

import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.testdata.InsightsCase
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class SessionInsightsTest {
    @Test
    fun 共有の見本どおりに数える() {
        val wrong = InsightsCase.all().flatMap { it.run() }
        assertEquals(emptyList(), wrong, wrong.joinToString("\n"))
    }

    @Test
    fun 何日続けても点は増えず_件数の合計は変わらない() {
        val recorder = InsightsRecorder(0)
        val minutes = 5 * 24 * 60
        for (minute in 0 until minutes) {
            val now = minute * 60_000L
            recorder.accept(List(3) { ChatEvent.Text("t", now, ChatAuthor("UC-a", "見本"), "見本") }, now)
            recorder.statistics(now, minute.toLong(), null)
        }
        val insights = recorder.snapshot()
        assertTrue(insights.chat.size in 120..240 && insights.viewers.size in 120..240, "${insights.chat.size}")
        assertEquals(minutes * 3L, insights.chat.sumOf { it.value })
        assertEquals(minutes - 1L, insights.viewers.last().value)
        assertEquals(emptyList(), insights.chatPeaks, "平らな配信で、盛り上がりを作らない")
    }

    @Test
    fun 何も数えていなければ空() {
        assertTrue(InsightsRecorder(0).snapshot().isEmpty)
    }
}
