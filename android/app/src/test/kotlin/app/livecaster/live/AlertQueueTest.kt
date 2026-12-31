package app.livecaster.live

import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import kotlin.test.assertEquals
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class AlertQueueTest {
    private var layer: Layer.Alert? = Layer.Alert(id = "a", frame = Frame.FULL, durationMs = 5_000)

    private fun superChat(id: String, tier: Int = 1) = ChatEvent.SuperChat(id, 0, ChatAuthor("c", "視聴者"), ChatAmount(1_000_000, "JPY", "￥1"), tier)

    private suspend fun TestScope.shown(vararg events: ChatEvent, forMs: Long = 60_000): List<String> {
        val queue = AlertQueue { layer }
        val seen = mutableListOf<String>()
        backgroundScope.launch { queue.run() }
        backgroundScope.launch { queue.current.collect { event -> event?.let { seen += it.id } } }
        queue.offer(events.toList())
        advanceTimeBy(forMs)
        return seen
    }

    @Test
    fun showsEveryAlertInOrder() = runTest {
        assertEquals((1..10).map(Int::toString), shown(*Array(10) { superChat("${it + 1}") }))
    }

    @Test
    fun keepsEachOnScreenForItsDuration() = runTest {
        assertEquals(listOf("1"), shown(superChat("1"), superChat("2"), forMs = 5_300))
    }

    @Test
    fun skipsSmallAmountsBelowTheChosenTier() = runTest {
        layer = layer?.copy(minTier = 3)
        assertEquals(listOf("big"), shown(superChat("small", tier = 2), superChat("big", tier = 3)))
    }

    @Test
    fun aMembershipGiftToManyRingsOnce() = runTest {
        val gifts = listOf(ChatEvent.MembershipGift("g", 0, ChatAuthor("c", "贈った人"), count = 5)) +
            (1..5).map { ChatEvent.MembershipGiftReceived("r$it", 0, ChatAuthor("r$it", "受け取った人"), giftEventId = "g") }
        assertEquals(listOf("g"), shown(*gifts.toTypedArray()))
    }

    @Test
    fun nothingPilesUpWhileTheSceneHasNoAlert() = runTest {
        val before = layer
        layer = null
        val queue = AlertQueue { layer }
        val seen = mutableListOf<String>()
        backgroundScope.launch { queue.run() }
        backgroundScope.launch { queue.current.collect { event -> event?.let { seen += it.id } } }
        queue.offer(listOf(superChat("old")))
        advanceTimeBy(1_000)
        layer = before
        queue.offer(listOf(superChat("new")))
        advanceTimeBy(1_000)
        assertEquals(listOf("new"), seen)
    }

    @Test
    fun 出し切れなかった通知を_次の配信に持ち越さない() = runTest {
        val queue = AlertQueue { layer }
        val seen = mutableListOf<String>()
        backgroundScope.launch { queue.current.collect { event -> event?.let { seen += it.id } } }
        val first = backgroundScope.launch { queue.run() }
        queue.offer((1..10).map { superChat("前$it") })
        advanceTimeBy(1_000)
        first.cancel()
        advanceTimeBy(1_000)
        backgroundScope.launch { queue.run() }
        queue.offer(listOf(superChat("次")))
        advanceTimeBy(1_000)
        assertEquals(listOf("前1", "次"), seen)
    }

    /** 落ちたあとに二度鳴らさないための印。鳴らす前に、鳴らさないと決めた分にも付ける。 */
    @Test
    fun marksEachTurnBeforeItRings() = runTest {
        layer = layer?.copy(minTier = 3)
        val turns = mutableListOf<String>()
        val queue = AlertQueue(onTurn = { turns += it.id + if (queueIsQuiet) "" else "!" }) { layer }
        backgroundScope.launch { queue.run() }
        backgroundScope.launch { queue.current.collect { queueIsQuiet = it == null } }
        queue.offer(listOf(superChat("small", tier = 2), superChat("big", tier = 3), superChat("next", tier = 3)))
        advanceTimeBy(1_000)
        assertEquals(listOf("small", "big"), turns)
        assertEquals("big", queue.current.value?.id)
        advanceTimeBy(5_000)
        assertEquals(listOf("small", "big", "next"), turns)
    }

    private var queueIsQuiet = true

    /** 落ちる前に「贈った」を知らせていれば、続きで「受け取った」を鳴らさない。 */
    @Test
    fun aGiftAnnouncedBeforeTheCrashStaysAnnounced() = runTest {
        val queue = AlertQueue { layer }
        val seen = mutableListOf<String>()
        backgroundScope.launch { queue.run() }
        backgroundScope.launch { queue.current.collect { event -> event?.let { seen += it.id } } }
        queue.remember(listOf(ChatEvent.MembershipGift("g", 0, ChatAuthor("c", "贈った人"), count = 5)))
        queue.offer(listOf(ChatEvent.MembershipGiftReceived("r", 0, ChatAuthor("r", "受け取った人"), giftEventId = "g"), superChat("1")))
        advanceTimeBy(10_000)
        assertEquals(listOf("1"), seen)
    }
}
