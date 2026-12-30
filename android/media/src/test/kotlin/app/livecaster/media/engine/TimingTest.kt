package app.livecaster.media.engine

import app.livecaster.media.EngineFailure
import org.junit.Test
import kotlin.random.Random
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class TimingTest {
    private val ms = 1_000_000L

    private fun passed(cameraFps: Int, fps: Int, jitterMs: Int = 0, seconds: Int = 10): Int {
        val pacer = FramePacer(fps)
        val random = Random(3)
        return (0 until cameraFps * seconds).count { i ->
            val jitter = if (jitterMs == 0) 0 else random.nextLong(-jitterMs * ms, jitterMs * ms)
            pacer.accept(1_000 * ms + i * 1_000_000_000L / cameraFps + jitter)
        }
    }

    @Test
    fun カメラと同じコマ数なら届く時刻が揺れても1コマも落とさない() {
        assertEquals(300, passed(cameraFps = 30, fps = 30, jitterMs = 5))
    }

    @Test
    fun 自動制御が下げたコマ数まで均等に間引く() {
        assertTrue(passed(30, 24) in 238..242, "${passed(30, 24)}")
        assertTrue(passed(30, 15, jitterMs = 3) in 148..152)
        assertTrue(passed(60, 30) in 299..301)
    }

    @Test
    fun カメラが長く止まっても戻ったあとにまとめて通さない() {
        val pacer = FramePacer(15)
        assertTrue(pacer.accept(0))
        val after = (0 until 30).count { pacer.accept(10_000 * ms + it * 33 * ms) }
        assertTrue(after in 14..16, "$after")
    }

    @Test
    fun 別の時計で届くカメラの時刻も音と同じ時計にそろえる() {
        val clock = SourceClock(usesBootTime = false)
        // 端末が1000秒眠っていて、2つの時計がその分ずれている。
        val boot = 5_000_000 * ms
        val monotonic = 4_000_000 * ms
        assertEquals(boot - 40 * ms, clock.toBootTime(monotonic - 40 * ms, boot, monotonic))
        assertEquals(40 * ms, clock.latencyNs)
    }

    @Test
    fun 申告と違う時計の値が来たら届いた時刻で代える() {
        val clock = SourceClock(usesBootTime = true)
        clock.toBootTime(1_000 * ms, 1_030 * ms, 0)
        assertEquals(2_000 * ms - 30 * ms, clock.toBootTime(5 * ms, 2_000 * ms, 0))
        assertEquals(2_000 * ms - 30 * ms, clock.toBootTime(9_000 * ms, 2_000 * ms, 0))
    }

    @Test
    fun 時刻は開始を0とし戻らない() {
        val gate = PtsGate(startNs = 100 * ms)
        assertNull(gate.next(99 * ms))
        assertEquals(0, gate.next(100 * ms))
        assertEquals(33_000, gate.next(133 * ms))
        assertNull(gate.next(133 * ms))
        assertNull(gate.next(120 * ms))
        assertEquals(34_000, gate.next(134 * ms))
    }

    @Test
    fun 止まった画から戻るときに2つの時刻をくっつけない() {
        val gate = PtsGate(startNs = 0)
        assertEquals(0, gate.next(0, minGapNs = 16 * ms))
        // 最後の画を 83 に描いた直後に、撮った時刻が 85 のコマが届く。
        assertEquals(83_000, gate.next(83 * ms, minGapNs = 16 * ms))
        assertNull(gate.next(85 * ms, minGapNs = 16 * ms))
        assertEquals(118_000, gate.next(118 * ms, minGapNs = 16 * ms))
    }

    @Test
    fun コマ数が半分になってもキーフレームは2秒ごとに頼む() {
        val schedule = KeyFrameSchedule(intervalSec = 2)
        var keys = 0
        var pending = false
        // 符号化器は「60コマごと」と数えていて、15fps では自分からは4秒ごとにしか出さない。頼めば次のコマで出す。
        for (i in 0 until 15 * 20) {
            val pts = i * 1_000_000L / 15
            val key = i % 60 == 0 || pending
            pending = false
            if (key) keys++
            schedule.onEncoded(pts, key)
            if (schedule.shouldRequest(pts)) pending = true
        }
        assertTrue(keys >= 10, "20秒で $keys 枚")
    }

    @Test
    fun 頼んだキーフレームが遅れても毎コマは頼まない() {
        val schedule = KeyFrameSchedule(intervalSec = 2)
        schedule.onEncoded(0, true)
        val requests = (1..150).count { schedule.shouldRequest(it * 33_333L) }
        assertEquals(3, requests)
    }

    @Test
    fun ウィジェットの更新は上限を超えず0なら止まる() {
        val limiter = RateLimiter()
        val at30fps = (0 until 300).count { limiter.tryAcquire(it * 33_333_333L, maxPerSec = 15) }
        assertTrue(at30fps in 145..151, "$at30fps")
        assertFalse(RateLimiter().tryAcquire(0, 0))
    }

    @Test
    fun 数が進んでいるあいだは固まったと見ない() {
        val stall = StallDetector(limitMs = 5_000)
        assertFalse((0L..60_000L step 1_000).any { stall.isStalled(count = it, nowMs = it) })
    }

    @Test
    fun 決めた長さ進まなければ固まったと見て数え直せる() {
        val stall = StallDetector(limitMs = 5_000)
        assertFalse(stall.isStalled(0, 100_000))
        assertFalse(stall.isStalled(0, 104_999))
        assertTrue(stall.isStalled(0, 105_000))
        stall.reset()
        assertFalse(stall.isStalled(0, 105_001))
        assertTrue(stall.isStalled(0, 110_001))
        assertFalse(stall.isStalled(1, 110_002))
    }

    @Test
    fun 直近だけの95パーセンタイルを返す() {
        val p = RollingPercentile(capacity = 100)
        assertNull(p.p95())
        repeat(100) { p.add(1_000f) }
        (1..100).forEach { p.add(it.toFloat()) }
        assertEquals(95f, p.p95())
    }

    @Test
    fun 同じ種類の不具合は両方の場所が直るまで消えない() {
        val board = ProblemBoard()
        board.set("video", EngineFailure.ENCODER)
        board.set("audio", EngineFailure.ENCODER)
        board.set("video", null)
        assertEquals(setOf(EngineFailure.ENCODER), board.problems.value.active)
        board.set("audio", null)
        assertEquals(emptySet(), board.problems.value.active)
    }
}
