package app.livecaster.core.youtube

import app.livecaster.core.Clock
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.time.Instant
import kotlin.test.assertEquals

class DailyQuotaLedgerTest {
    @get:Rule
    val folder = TemporaryFolder()

    private class WallClock(var now: String) : Clock {
        override fun monotonicMs() = 0L
        override fun epochMs() = Instant.parse(now).toEpochMilli()
    }

    private fun reset(ledger: QuotaLedger) = Instant.ofEpochMilli(ledger.resetsAtEpochMs()).toString()

    @Test
    fun 太平洋時間の午前0時に戻る_夏時間も考える() {
        // 冬は UTC-8、夏は UTC-7。
        val clock = WallClock("2026-12-31T07:59:59Z")
        val ledger = DailyQuotaLedger(clock, FileQuotaStore(File(folder.root, "q.json")))
        ledger.record(ApiMethod.CHAT_BAN_INSERT)
        assertEquals(9_800, ledger.remaining())
        assertEquals("2026-12-31T08:00:00Z", reset(ledger))
        clock.now = "2026-12-31T08:00:00Z"
        assertEquals(10_000, ledger.remaining())
        clock.now = "2027-07-01T06:00:00Z"
        assertEquals("2027-07-01T07:00:00Z", reset(ledger))
        // 夏時間に変わる日（2027-03-14）は23時間しか無い。
        clock.now = "2027-03-14T08:00:00Z"
        assertEquals("2027-03-15T07:00:00Z", reset(ledger))
    }

    @Test
    fun アプリを開き直しても続きから数え_使い切った印も残る() {
        val file = File(folder.root, "deep/q.json")
        val clock = WallClock("2026-12-30T10:00:00Z")
        DailyQuotaLedger(clock, FileQuotaStore(file)).apply {
            record(ApiMethod.CHAT_STREAM_LIST)
            record(ApiMethod.BROADCASTS_INSERT)
        }
        assertEquals(9_994, DailyQuotaLedger(clock, FileQuotaStore(file)).remaining())
        DailyQuotaLedger(clock, FileQuotaStore(file)).markExhausted()
        assertEquals(0, DailyQuotaLedger(clock, FileQuotaStore(file)).remaining())
        clock.now = "2026-12-31T10:00:00Z"
        assertEquals(10_000, DailyQuotaLedger(clock, FileQuotaStore(file)).remaining())
    }

    @Test
    fun 上限を配られたら_使った分はそのまま残りだけが変わる() {
        val clock = WallClock("2026-12-30T10:00:00Z")
        val ledger = DailyQuotaLedger(clock, FileQuotaStore(File(folder.root, "q.json")))
        ledger.record(ApiMethod.CHAT_BAN_INSERT)
        ledger.dailyLimit = 20_000
        assertEquals(19_800, ledger.remaining())
        ledger.dailyLimit = 100
        assertEquals(0, ledger.remaining())
        ledger.dailyLimit = 20_000
        ledger.markExhausted()
        assertEquals(0, ledger.remaining(), "サーバーが使い切ったと言ったら、上限を上げても戻らない")
    }

    @Test
    fun 壊れた記録や書けない場所でも落ちない() {
        val clock = WallClock("2026-12-30T10:00:00Z")
        val broken = folder.newFile().apply { writeText("{") }
        assertEquals(10_000, DailyQuotaLedger(clock, FileQuotaStore(broken)).remaining())
        val blocked = File(folder.newFile(), "q.json")
        val ledger = DailyQuotaLedger(clock, FileQuotaStore(blocked), dailyLimit = 10)
        repeat(3) { ledger.record(ApiMethod.CHAT_LIST) }
        assertEquals(0, ledger.remaining())
    }
}
