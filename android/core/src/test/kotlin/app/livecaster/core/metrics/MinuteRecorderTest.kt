package app.livecaster.core.metrics

import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** 計測のまとめ方は、両 OS の見本（`testdata/db/minutes`）で data の試験が確かめる。ここは反応の数え方。 */
class MinuteRecorderTest {
    private fun text(atMs: Long) = ChatEvent.Text("t$atMs", atMs, ChatAuthor("UC-a", "見本"), "見本")

    @Test
    fun 一件も無ければ_何も書かない() {
        assertNull(MinuteRecorder().finish())
        assertEquals(emptyList(), ReactionRecorder(0).takeChanged())
    }

    @Test
    fun 遅れて届いたコメントは_投稿された分に足し_変わった分だけを渡す() {
        val recorder = ReactionRecorder(0)
        recorder.accept(listOf(text(1_000), text(61_000)), 62_000)
        recorder.statistics(62_000, viewers = 5, likes = null)
        recorder.statistics(63_000, viewers = 3, likes = 2)
        assertEquals(listOf(ReactionMinute(0, chatCount = 1), ReactionMinute(1, 5, 2, 1)), recorder.takeChanged())
        recorder.accept(listOf(text(2_000)), 125_000)
        assertEquals(listOf(ReactionMinute(0, chatCount = 2)), recorder.takeChanged())
        assertEquals(emptyList(), recorder.takeChanged())
    }

    @Test
    fun 配信を始めるずっと前のコメントは数えない() {
        val recorder = ReactionRecorder(10_000_000)
        recorder.accept(listOf(text(1_000)), 10_000_000)
        assertEquals(emptyList(), recorder.takeChanged())
    }
}
