package app.livecaster.stream

import app.livecaster.core.encoded.EncodedFrame.Kind
import org.junit.Test
import kotlin.random.Random
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class TimingTest {
    @Test
    fun 間隔は倍々に延びて頭打ちになり_続いたら戻せる() {
        val backoff = Backoff(ReconnectPolicy(jitter = 0.0), Random(1))
        assertEquals(listOf(1_000L, 2_000, 4_000, 8_000, 16_000, 30_000, 30_000), List(7) { backoff.nextDelayMs() })
        backoff.reset()
        assertEquals(1_000, backoff.nextDelayMs())
    }

    @Test
    fun ばらつきは縮める方向だけで_決めた割合を超えない() {
        val backoff = Backoff(ReconnectPolicy(initialDelayMs = 30_000), Random(7))
        val delays = List(10_000) { backoff.nextDelayMs() }
        assertTrue(delays.all { it in 24_000..30_000 })
        assertTrue(delays.toSet().size > 1_000)
    }

    @Test
    fun 時刻は進んだ分だけ進み_映像と音の前後の届き方では動かない() {
        val timeline = Timeline()
        assertEquals(0, timeline.map(Kind.VIDEO, 0, 0))
        assertEquals(33, timeline.map(Kind.VIDEO, 33_333, 33))
        assertEquals(10, timeline.map(Kind.AUDIO, 10_000, 34))
        assertEquals(600_000, timeline.map(Kind.VIDEO, 600_000_000, 600_000))
    }

    @Test
    fun 元の時刻が0に戻っても_止まっていた長さを空けて続きになる() {
        val timeline = Timeline()
        timeline.map(Kind.VIDEO, 60_000_000, 100_000)
        timeline.map(Kind.AUDIO, 60_010_000, 100_010)
        assertEquals(63_010, timeline.map(Kind.VIDEO, 0, 103_010))
        assertEquals(63_020, timeline.map(Kind.AUDIO, 10_000, 103_020))
        assertEquals(64_010, timeline.map(Kind.VIDEO, 1_000_000, 104_010))
    }

    @Test
    fun 同じ種類の時刻は決して戻らない() {
        val timeline = Timeline()
        assertEquals(100, timeline.map(Kind.VIDEO, 100_000, 0))
        assertEquals(100, timeline.map(Kind.VIDEO, 90_000, 10))
        assertEquals(110, timeline.map(Kind.VIDEO, 110_000, 20))
    }
}
