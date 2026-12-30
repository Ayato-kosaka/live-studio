package app.livecaster.core.chat

import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class SpamDetectorTest {
    private val detector = SpamDetector()

    private fun check(id: Int, by: String, body: String, atMs: Long = id * 1_000L) = detector.check(text("$id", by, atMs, body))?.reason

    @Test
    fun ふつうの会話は選ばない() {
        // みんなが同じお祝いを言うのは迷惑ではない。
        repeat(50) { assertNull(check(it, "u$it", "おめでとう！")) }
        repeat(5) { assertNull(check(100 + it * 30, "x", "8")) }
    }

    @Test
    fun 同じ文のくり返しは_全角や空白を変えても選ぶ() {
        assertNull(check(1, "a", "BUY now"))
        assertNull(check(2, "a", "buy  now"))
        assertNull(check(3, "a", "ＢＵＹ now"))
        assertEquals(SpamReason.REPEATED, check(4, "a", "buy now"))
        assertNull(check(5, "b", "buy now"))
    }

    @Test
    fun 短い間の大量の投稿と_使い回しのリンクを選ぶ() {
        val flood = (1..10).map { check(it, "a", "本文$it", atMs = it * 500L) }
        assertEquals(List(9) { null } + SpamReason.FLOOD, flood)
        assertNull(check(20, "p", "見て https://spam.example/x"))
        assertNull(check(21, "q", "見て https://spam.example/x"))
        assertEquals(SpamReason.COPIED_LINK, check(22, "r", "見て https://spam.example/x"))
    }

    @Test
    fun 配信者とモデレーターは対象にしない() {
        repeat(20) {
            val event = text("$it", "o", it * 100L, "同じ")
            assertNull(detector.check(event.copy(author = event.author.copy(isOwner = true))))
            assertNull(detector.check(event.copy(author = event.author.copy(isModerator = true))))
        }
    }

    @Test
    fun 覚えておく量に上限がある() {
        val small = SpamDetector(SpamRules(remembered = 10))
        repeat(1_000) { small.check(text("$it", "u$it", 0, "https://a.example/$it")) }
        // 古い分を忘れていれば、同じ人の昔の投稿は数えない。
        repeat(3) { assertNull(small.check(text("x$it", "u1", 0, "https://a.example/1"))) }
        assertEquals(SpamReason.REPEATED, small.check(text("x4", "u1", 0, "https://a.example/1"))?.reason)
    }
}
