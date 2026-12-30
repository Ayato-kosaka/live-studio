package app.livecaster.live

import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.fake.FakeChatHub
import app.livecaster.fake.FakeClock
import app.livecaster.fake.FakeLiveApi
import kotlinx.coroutines.test.runTest
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ModerationTest {
    private val clock = FakeClock()
    private val api = FakeLiveApi()
    private val hub = FakeChatHub().apply { start("chat") }
    private val moderation = Moderation(api, hub, clock)
    private val author = ChatAuthor("c1", "視聴者A")

    private fun text(id: String, by: ChatAuthor = author) = ChatEvent.Text(id, 0, by, "こんにちは")

    private fun shown() = hub.display.value.events.map { it.id }

    @Test
    fun aTimedOutPersonComesBackAfterwards() = runTest {
        hub.receive(text("1"), text("2", ChatAuthor("c2", "視聴者B")))
        assertTrue(moderation.restrict("chat", author, 300))
        assertEquals(listOf("2"), shown())
        hub.receive(text("3"))
        assertEquals(listOf("2", "3"), shown())
        clock.nowMs += 299_000
        moderation.dropExpired()
        assertEquals(1, moderation.restrictions.value.size)
        clock.nowMs += 1_000
        moderation.dropExpired()
        assertTrue(moderation.restrictions.value.isEmpty())
    }

    @Test
    fun aBannedPersonCanBeReleased() = runTest {
        hub.receive(text("1"))
        assertTrue(moderation.restrict("chat", author, null))
        assertTrue(shown().isEmpty())
        assertTrue(moderation.release(moderation.restrictions.value.single()))
        assertTrue(moderation.restrictions.value.isEmpty())
        assertEquals(listOf("ban-c1"), api.unbanned)
    }

    @Test
    fun aFailedRequestChangesNothingOnScreen() = runTest {
        hub.receive(text("1"))
        api.nextError = LiveApiError.FORBIDDEN
        assertFalse(moderation.restrict("chat", author, null))
        api.nextError = LiveApiError.TRANSIENT
        assertFalse(moderation.delete(text("1")))
        assertEquals(listOf("1"), shown())
        assertTrue(moderation.restrictions.value.isEmpty())
    }
}
