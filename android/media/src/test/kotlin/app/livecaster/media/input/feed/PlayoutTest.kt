package app.livecaster.media.input.feed

import org.junit.Test
import kotlin.random.Random
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class PlayoutTest {
    @Test
    fun 届く間隔が揺れても_出す間隔はそろう() {
        val clock = PlayoutClock(delayUs = 150_000)
        val random = Random(1)
        val shown = (0 until 300).map { i ->
            val pts = i * 33_333L
            val now = 5_000_000 + pts + random.nextLong(0, 100_000)
            clock.onArrival(pts, now)
            now + clock.waitUs(pts, now)
        }
        val gaps = shown.drop(30).zipWithNext { a, b -> b - a }
        assertTrue(gaps.all { it in 23_000L..43_000L }, "${gaps.min()}〜${gaps.max()}")
    }

    @Test
    fun 送り手の時計が速くても遅くても_遅れが積もらない() {
        for (drift in listOf(0.9995, 1.0005)) {
            val clock = PlayoutClock(delayUs = 150_000)
            var wait = 0L
            for (i in 0 until 30 * 3_600) {
                val pts = i * 33_333L
                val now = (pts * drift).toLong() + 1_000_000
                clock.onArrival(pts, now)
                wait = clock.waitUs(pts, now)
            }
            assertTrue(wait in 130_000L..170_000L, "$drift → $wait")
        }
    }

    @Test
    fun 時刻を付け直されても_待ち続けない() {
        val clock = PlayoutClock(delayUs = 150_000)
        clock.onArrival(60_000_000, 100_000_000)
        clock.onArrival(0, 101_000_000)
        assertEquals(150_000, clock.waitUs(0, 101_000_000))
        clock.onArrival(90_000_000, 101_100_000)
        assertEquals(150_000, clock.waitUs(90_000_000, 101_100_000))
    }

    private fun tone(from: Int, count: Int) = FloatArray(count * 2) { (from + it / 2).toFloat() }

    @Test
    fun 音は決めた長さまで溜めてから_切れ目なく出す() {
        val buffer = JitterBuffer(targetFrames = 100, maxFrames = 300)
        val out = FloatArray(80)
        buffer.write(tone(1, 60), 60)
        buffer.read(out)
        assertTrue(out.all { it == 0f })
        buffer.write(tone(61, 60), 60)
        val heard = mutableListOf<Float>()
        repeat(3) {
            buffer.read(out)
            heard += out.filterIndexed { i, _ -> i % 2 == 0 }
        }
        assertEquals((1..120).map(Int::toFloat), heard)
        // 空になったら、また溜まるまで出さない。
        buffer.read(out)
        buffer.write(tone(200, 60), 60)
        buffer.read(out)
        assertTrue(out.all { it == 0f })
    }

    @Test
    fun 溜まりすぎたら古い方を捨てて_遅れを戻す() {
        val buffer = JitterBuffer(targetFrames = 100, maxFrames = 300)
        for (i in 0 until 6) buffer.write(tone(1 + i * 50, 50), 50)
        buffer.write(tone(301, 50), 50)
        val out = FloatArray(200)
        buffer.read(out)
        assertEquals(251f, out[0])
        assertEquals(350f, out[198])
        buffer.write(tone(1, 1_000), 1_000)
        buffer.read(out)
        assertEquals(701f, out[0])
    }
}
