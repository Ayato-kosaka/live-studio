package app.livecaster.core.chat

import app.livecaster.core.youtube.ApiMethod
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** 1日の割り当てを、本物の配り方のまま24時間使ってみる（時計だけを進める）。数字は `docs/results/chat-quota.md`。 */
@OptIn(ExperimentalCoroutinesApi::class)
class QuotaDayTest {
    private class Day(scope: TestScope, talking: Boolean, pacer: QuotaPacer) {
        val clock = VirtualClock(scope)
        val ledger = FakeLedger(clock, resetsAt = START_EPOCH_MS + 24 * HOUR)
        val stream = ScriptedSource(
            ChatSource.Kind.STREAM, clock,
            rest = Script.Pages(listOf(ChatPage(if (talking) listOf(text("a")) else emptyList(), "next")), 10_000),
        )
        val poll = ScriptedSource(ChatSource.Kind.POLL, clock)
        val hub = DefaultChatHub(scope.backgroundScope, clock, ledger, stream, poll, pacer = pacer, random = Random(1))
        var stoppedAtMs: Long? = null

        init {
            hub.start("chat")
            // 視聴者数と高評価。アプリと同じ間隔で読む。
            scope.backgroundScope.launch {
                while (true) {
                    ledger.record(ApiMethod.VIDEOS_LIST)
                    delay(pacer.statisticsPeriodMs(ledger.remaining()))
                }
            }
            scope.backgroundScope.launch {
                hub.state.collect { if (it.connection == ChatConnection.QUOTA_EXHAUSTED && stoppedAtMs == null) stoppedAtMs = clock.monotonicMs() }
            }
        }

        /** [hour] 時間目に、接続を閉じてから次に開くまで空けている秒数。 */
        fun gapSec(hour: Int): Long? {
            val next = stream.openedAt.indexOfFirst { it >= hour * HOUR }
            return if (next < 1) null else (stream.openedAt[next] - stream.openedAt[next - 1]) / 1_000 - 10
        }
    }

    private fun TestScope.day(talking: Boolean, pacer: QuotaPacer = QuotaPacer()): Day {
        val day = Day(this, talking, pacer)
        advanceTimeBy(24 * HOUR - 1)
        runCurrent()
        val gaps = HOURS.joinToString { "${it}時間 ${day.gapSec(it) ?: "-"}秒" }
        println("${if (talking) "話し続ける" else "静か"}・上限${pacer.maxPeriodMs / 1_000}秒: 読めた時間 ${(day.stoppedAtMs ?: (24 * HOUR)) / 360_000 / 10.0}時間、空き $gaps")
        return day
    }

    @Test
    fun 話し続ける配信でも_20時間は途切れず読める() = runTest {
        val day = day(talking = true)
        assertTrue((day.stoppedAtMs ?: Long.MAX_VALUE) > 20 * HOUR, "${day.stoppedAtMs}")
        assertTrue(day.gapSec(2)!! <= 3 && day.gapSec(5)!! <= 20 && day.gapSec(10)!! <= 90)
    }

    @Test
    fun 静かな配信なら_24時間読める() = runTest {
        assertEquals(null, day(talking = false).stoppedAtMs)
    }

    @Test
    fun 上限60秒のままだと_半日ももたない() = runTest {
        assertTrue(day(talking = true, QuotaPacer(maxPeriodMs = 60_000)).stoppedAtMs!! < 12.5 * HOUR)
    }

    private companion object {
        const val HOUR = 3_600_000L
        val HOURS = listOf(1, 2, 3, 5, 8, 10, 12, 16, 20)
    }
}
