package app.livecaster.core.youtube

import app.livecaster.core.Clock
import app.livecaster.core.LiveCasterJson
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/** 1日ぶんの使った量。[date] は太平洋時間の日付（例 `2026-12-30`）。 */
@Serializable
data class QuotaUsage(val date: String, val used: Int, val exhausted: Boolean = false)

interface QuotaStore {
    /** 無い・壊れているなら null。 */
    fun load(): QuotaUsage?

    /** 書けなくても投げない（数が少しずれるだけで、配信を止める理由にならない）。 */
    fun save(usage: QuotaUsage)
}

/** 1つのファイルに残す。書いている途中で電源が落ちても、前の内容が残る。 */
class FileQuotaStore(private val file: File) : QuotaStore {
    override fun load(): QuotaUsage? = try {
        LiveCasterJson.decodeFromString(QuotaUsage.serializer(), file.readText())
    } catch (_: IOException) {
        null
    } catch (_: SerializationException) {
        null
    }

    override fun save(usage: QuotaUsage) {
        try {
            file.absoluteFile.parentFile?.mkdirs()
            val next = File(file.absoluteFile.parentFile, "${file.name}.tmp")
            next.writeText(LiveCasterJson.encodeToString(QuotaUsage.serializer(), usage))
            Files.move(next.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        } catch (_: IOException) {
            // 上の約束どおり。
        }
    }
}

/** [QuotaLedger] の実装。アプリで1つだけ作り、コメントの取得と配信枠の操作の両方に渡す。 */
class DailyQuotaLedger(
    private val clock: Clock,
    private val store: QuotaStore,
    dailyLimit: Int = DEFAULT_DAILY_LIMIT,
) : QuotaLedger {
    /** この1台が1日に使ってよい量。遠隔の設定（`quotaPerDevice`）で変わる。 */
    @Volatile
    override var dailyLimit: Int = dailyLimit
        set(value) {
            require(value > 0)
            field = value
        }

    private var usage: QuotaUsage = store.load() ?: QuotaUsage(today().toString(), 0)

    init {
        require(dailyLimit > 0)
    }

    @Synchronized
    override fun record(method: ApiMethod) {
        val now = current()
        usage = now.copy(used = now.used + method.units)
        store.save(usage)
    }

    @Synchronized
    override fun remaining(): Int = with(current()) { if (exhausted) 0 else (dailyLimit - used).coerceAtLeast(0) }

    override fun resetsAtEpochMs(): Long = today().plusDays(1).atStartOfDay(PACIFIC).toInstant().toEpochMilli()

    @Synchronized
    override fun markExhausted() {
        usage = current().copy(exhausted = true)
        store.save(usage)
    }

    private fun current(): QuotaUsage {
        val date = today().toString()
        if (usage.date != date) usage = QuotaUsage(date, 0)
        return usage
    }

    private fun today(): LocalDate = Instant.ofEpochMilli(clock.epochMs()).atZone(PACIFIC).toLocalDate()

    companion object {
        /** YouTube が既定で割り当てる量。 */
        const val DEFAULT_DAILY_LIMIT = 10_000
        private val PACIFIC: ZoneId = ZoneId.of("America/Los_Angeles")
    }
}
