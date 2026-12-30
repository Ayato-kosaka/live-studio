package app.livecaster.fakeyt

import app.livecaster.core.Clock
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.youtube.GrantStore
import app.livecaster.core.youtube.OAuthGrant
import app.livecaster.core.youtube.QuotaStore
import app.livecaster.core.youtube.QuotaUsage
import kotlinx.coroutines.delay
import kotlin.test.fail

object SystemClock : Clock {
    override fun monotonicMs(): Long = System.nanoTime() / 1_000_000

    override fun epochMs(): Long = System.currentTimeMillis()
}

class MemoryQuotaStore : QuotaStore {
    private var usage: QuotaUsage? = null

    override fun load() = usage

    override fun save(usage: QuotaUsage) {
        this.usage = usage
    }
}

class MemoryGrantStore(private var grant: OAuthGrant? = null) : GrantStore {
    override fun load() = grant

    override fun save(grant: OAuthGrant) {
        this.grant = grant
    }

    override fun clear() {
        grant = null
    }
}

fun text(id: String, by: String = "a") = ChatEvent.Text(id, System.currentTimeMillis(), ChatAuthor("UC-$by", "見本$by"), "本文 $id")

/** 本物の時間で動く試験で、条件が満たされるまで待つ。 */
suspend fun eventually(what: String, limitMs: Long = 15_000, condition: () -> Boolean) {
    val deadline = System.nanoTime() + limitMs * 1_000_000
    while (!condition()) {
        if (System.nanoTime() > deadline) fail("$limitMs ms 待っても: $what")
        delay(10)
    }
}
