package app.livecaster.fakeyt

import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.testdata.TestData
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class ChatLoadTest {
    private val load = TestData.strictJson.decodeFromString(
        ChatLoad.serializer(),
        TestData.text("load/viewers-10k.json"),
    )

    @Test
    fun 仕様の負荷の形になっている() {
        assertTrue(load.phases.any { it.eventsPerSecond == 500 && it.seconds == 600 })
        assertEquals(306_000, load.totalEvents)
        assertEquals(3_060, load.totalSupport)
    }

    @Test
    fun 発生した件数が計算と合い_IDが重ならず_時刻が戻らない() {
        var total = 0L
        var support = 0L
        var seconds = 0
        var last = Long.MIN_VALUE
        val ids = HashSet<String>()
        for (batch in load.seconds(startMs = 1_000)) {
            seconds++
            for (event in batch) {
                total++
                if (event is ChatEvent.Support) support++
                assertTrue(ids.add(event.id))
                assertTrue(event.publishedAtMs >= last)
                last = event.publishedAtMs
            }
        }
        assertEquals(load.totalSeconds, seconds)
        assertEquals(load.totalEvents, total)
        assertEquals(load.totalSupport, support)
        assertEquals(1_000L + load.totalSeconds * 1_000L - 20, last)
    }
}
