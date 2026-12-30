package app.livecaster.core.chat

import app.livecaster.core.Clock
import app.livecaster.core.youtube.ApiMethod
import app.livecaster.core.youtube.QuotaLedger
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.currentTime

const val START_EPOCH_MS = 1_798_624_800_000L

/** 仮想の時刻で動く時計。 */
@OptIn(ExperimentalCoroutinesApi::class)
class VirtualClock(private val scope: TestScope) : Clock {
    override fun monotonicMs(): Long = scope.currentTime

    override fun epochMs(): Long = START_EPOCH_MS + scope.currentTime
}

class FakeLedger(private val clock: Clock, var left: Int = 10_000, var resetsAt: Long = START_EPOCH_MS + 20 * 3_600_000L) : QuotaLedger {
    override val dailyLimit = 10_000
    val calls = ArrayList<ApiMethod>()

    override fun record(method: ApiMethod) {
        remaining()
        calls += method
        left = (left - method.units).coerceAtLeast(0)
    }

    override fun remaining(): Int {
        if (clock.epochMs() >= resetsAt) {
            left = dailyLimit
            resetsAt += 24 * 3_600_000L
        }
        return left
    }

    override fun resetsAtEpochMs(): Long {
        remaining()
        return resetsAt
    }

    override fun markExhausted() {
        left = 0
    }
}

/** 1回の open がすること。 */
sealed interface Script {
    data class Pages(val pages: List<ChatPage>, val holdMs: Long = 0) : Script

    data class Fail(val error: ChatSourceError, val after: List<ChatPage> = emptyList(), val retryAfterMs: Long? = null) : Script

    data class Crash(val cause: RuntimeException) : Script
}

/** 台本どおりに返す取得口。台本が尽きたら [rest] をくり返す。null なら黙ったまま開いている。 */
class ScriptedSource(
    override val kind: ChatSource.Kind,
    private val clock: Clock,
    vararg script: Script,
    private val rest: Script? = null,
) : ChatSource {
    private val script = ArrayDeque(script.toList())
    val tokens = ArrayList<String?>()
    val openedAt = ArrayList<Long>()

    override fun open(liveChatId: String, pageToken: String?): Flow<ChatPage> = flow {
        tokens += pageToken
        openedAt += clock.monotonicMs()
        when (val step = script.removeFirstOrNull() ?: rest) {
            null -> awaitCancellation()
            is Script.Pages -> {
                step.pages.forEach { emit(it) }
                delay(step.holdMs)
            }
            is Script.Fail -> {
                step.after.forEach { emit(it) }
                throw ChatSourceException(step.error, step.retryAfterMs)
            }
            is Script.Crash -> throw step.cause
        }
    }
}

fun page(vararg events: ChatEvent, token: String? = "next", polling: Long? = null) = ChatPage(events.toList(), token, polling)

fun author(id: String) = ChatAuthor("UC-$id", "見本$id")

fun text(id: String, by: String = "a", atMs: Long = START_EPOCH_MS, body: String = "本文 $id") =
    ChatEvent.Text(id, atMs, author(by), body)

fun superChat(id: String, by: String = "a", atMs: Long = START_EPOCH_MS) =
    ChatEvent.SuperChat(id, atMs, author(by), ChatAmount(500_000_000, "JPY", "¥500"), 3)
