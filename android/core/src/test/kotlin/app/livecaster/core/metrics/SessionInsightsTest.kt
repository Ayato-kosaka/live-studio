package app.livecaster.core.metrics

import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.testdata.InsightsCase
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import org.junit.Test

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

    @Test
    fun 保存した分から戻しても_続けて数えたときと同じになる() {
        val who = ChatAuthor("UC-a", "見本")
        fun gift(combo: Int) = ChatEvent.Gift("g", 60_000, who, "花", 10, comboCount = combo)
        val before = listOf(
            ChatEvent.SuperChat("1", 1_000, who, ChatAmount(500_000_000, "JPY", ""), 1),
            ChatEvent.NewMember("2", 2_000, who),
            gift(3),
        )
        val after = listOf(gift(5), ChatEvent.SuperChat("3", 130_000, who, ChatAmount(1_000_000, "USD", ""), 1))
        val through = InsightsRecorder(0)
        val reactions = ReactionRecorder(0)
        through.accept(before, 60_000)
        through.statistics(60_000, 12, 3)
        reactions.accept(before, 60_000)
        reactions.statistics(60_000, 12, 3)

        val again = InsightsRecorder(0)
        reactions.takeChanged().forEach(again::restore)
        before.forEach(again::restore)
        assertEquals(through.snapshot(), again.snapshot())
        through.accept(after, 130_000)
        again.accept(after, 130_000)
        assertEquals(through.snapshot(), again.snapshot())
        assertEquals(50, again.snapshot().jewels, "連打は、増えた分だけを足す")
    }
}
