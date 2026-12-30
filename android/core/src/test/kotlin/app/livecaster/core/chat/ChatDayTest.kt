package app.livecaster.core.chat

import app.livecaster.core.metrics.InsightsRecorder
import app.livecaster.core.youtube.ApiMethod
import app.livecaster.core.youtube.QuotaLedger
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.minutes

/**
 * 24時間ぶんのコメント（毎秒50件・432万件）を、時計だけを速めて流す（仕様6章「増え続けない」）。
 * 数字は `docs/results/chat-day.md`。割り当ての間隔は `QuotaDayTest` で見るので、ここでは入れない。
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ChatDayTest {
    /** 減らない割り当て。 */
    private class EndlessLedger : QuotaLedger {
        override val dailyLimit = 1_000_000_000

        override fun record(method: ApiMethod) = Unit

        override fun remaining() = dailyLimit

        override fun resetsAtEpochMs() = START_EPOCH_MS + 7 * 24 * HOUR

        override fun markExhausted() = Unit
    }

    /** 毎秒50件。約10秒で閉じ、開き直すと直前の75件をもう一度送る。100件に1件は投げ銭か加入。 */
    private class DaySource(private val clock: VirtualClock) : ChatSource {
        override val kind = ChatSource.Kind.STREAM
        var sent = 0L
            private set

        override fun open(liveChatId: String, pageToken: String?): Flow<ChatPage> = flow {
            emit(ChatPage((maxOf(0, sent - 75) until sent).map(::event), "$sent"))
            repeat(10) {
                delay(1_000)
                val from = sent
                sent += 50
                emit(ChatPage((from until sent).map(::event), "$sent"))
            }
        }

        private fun event(number: Long): ChatEvent {
            val id = "e$number"
            val by = "u${number % 5_000}"
            // 開始からの時刻は番号で決まるので、送り直しても同じになる。
            val atMs = minOf(START_EPOCH_MS + (number / 50 + 1) * 1_000, clock.epochMs())
            return when {
                number % 100 != 0L -> text(id, by, atMs, "見本の文 $number")
                number % 1_000 == 0L -> ChatEvent.NewMember(id, atMs, author(by), level = "応援")
                else -> superChat(id, by, atMs)
            }
        }
    }

    private fun usedMb(): Double {
        val runtime = Runtime.getRuntime()
        repeat(2) { System.gc() }
        return (runtime.totalMemory() - runtime.freeMemory()) / 1e6
    }

    private fun TestScope.flowADay(): List<Double> {
        val clock = VirtualClock(this)
        val source = DaySource(clock)
        val hub = DefaultChatHub(backgroundScope, clock, EndlessLedger(), source, ScriptedSource(ChatSource.Kind.POLL, clock), random = Random(1))
        val insights = InsightsRecorder(START_EPOCH_MS)
        var received = 0L
        var support = 0L
        var largestDisplay = 0
        backgroundScope.launch {
            hub.batches("insights").collect { batch ->
                received += batch.events.size
                support += batch.events.count { it is ChatEvent.Support }
                insights.accept(batch.events, clock.epochMs())
            }
        }
        backgroundScope.launch { hub.display.collect { largestDisplay = maxOf(largestDisplay, it.events.size) } }
        hub.start("chat")
        val memory = (1..24).map { hour ->
            advanceTimeBy(HOUR)
            insights.statistics(clock.epochMs(), viewers = 100L * hour, likes = hour.toLong())
            usedMb().also { println("$hour 時間: ${"%,d".format(received)}件・残るメモリ ${"%.2f".format(it)} MB") }
        }
        // 最後の1秒の分は、届く途中のことがある。
        assertTrue(source.sent >= 4_310_000, "${source.sent}")
        assertTrue(source.sent - received in 0..50, "送った ${source.sent}・届いた $received")
        assertTrue(support >= received / 100, "$support")
        assertTrue(largestDisplay <= 4_000, "$largestDisplay")
        val result = insights.snapshot()
        assertEquals(received, result.chat.sumOf { it.value })
        assertTrue(result.chat.size <= 720)
        println("届いた ${"%,d".format(received)}件・投げ銭と加入 ${"%,d".format(support)}件・一覧の最大 ${largestDisplay}件・移り変わりの区切り ${result.chat.size}")
        return memory
    }

    @Test
    fun 一日ぶんを流しても_メモリが増え続けず_取りこぼさない() = runTest(timeout = 10.minutes) {
        val memory = flowADay()
        // 重複の記憶は、普通のコメント（5万件）が20分、投げ銭・加入（1万件）が約5時間半で埋まる。それより後は増えない。
        val steady = memory.drop(8)
        val middle = steady.indices.average()
        val perHour = steady.indices.sumOf { (it - middle) * (steady[it] - steady.average()) } / steady.indices.sumOf { (it - middle) * (it - middle) }
        println("9時間目からの傾き: 毎時 ${"%.4f".format(perHour)} MB")
        assertTrue(perHour < 0.02, "毎時 $perHour MB 増えている")
    }

    private companion object {
        const val HOUR = 3_600_000L
    }
}
