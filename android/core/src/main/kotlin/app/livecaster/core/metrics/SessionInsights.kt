package app.livecaster.core.metrics

import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatEvent
import kotlinx.serialization.Serializable

/** 開始からの時刻と値。 */
@Serializable
data class InsightPoint(val atMs: Long, val value: Long)

/** 1つの通貨の合計。通貨をまたいで足さない（換算の率が分からないため）。 */
@Serializable
data class MoneyTotal(val currency: String, val micros: Long, val count: Int)

/**
 * 終えたあとに見せる、配信の移り変わり（F-34）。コメントの本文・投稿した人・送った人は持たない。
 *
 * [viewers] は区切りごとの最大、[chat] は区切りごとの件数で、どちらも [stepMs] きざみ。値が無い区切りは入れない。
 */
@Serializable
data class SessionInsights(
    val stepMs: Long,
    val viewers: List<InsightPoint> = emptyList(),
    val chat: List<InsightPoint> = emptyList(),
    /** コメントが集まった1分間。多い順。 */
    val chatPeaks: List<InsightPoint> = emptyList(),
    /** スーパーチャットとステッカー。多い順。 */
    val money: List<MoneyTotal> = emptyList(),
    val newMembers: Int = 0,
    val giftedMembers: Int = 0,
    /** ギフトの Jewels の合計。 */
    val jewels: Long = 0,
    /** 最後に読めた高評価の数。 */
    val likes: Long? = null,
) {
    val isEmpty: Boolean
        get() = viewers.isEmpty() && chat.isEmpty() && money.isEmpty() && newMembers == 0 && giftedMembers == 0 && jewels == 0L && likes == null

    companion object {
        /** 時計のずれや、つないだ直後に届く始める前の投稿は、開始のこれより前なら数えない。 */
        const val SLACK_MS = 10_000L
    }
}

/**
 * 配信中に [SessionInsights] を数える。1件ずつは持たず、区切りごとの数だけを持つので、何時間続けても使うメモリは変わらない。
 * 1つのスレッドから使う。
 */
class InsightsRecorder(
    private val startedAtEpochMs: Long,
    private val slackMs: Long = SessionInsights.SLACK_MS,
) {
    private var minutesPerSlot = 1
    private val chat = LongArray(SLOTS)
    private val viewers = LongArray(SLOTS) { NONE }
    private var used = 0
    private val money = LinkedHashMap<String, MoneyTotal>()
    private var newMembers = 0
    private var giftedMembers = 0
    private var jewels = 0L
    private var likes: Long? = null

    /** 連打の途中のギフト。同じ ID で数だけが増えて届くので、増えた分だけを足す。 */
    private val combos = object : LinkedHashMap<String, Int>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Int>): Boolean = size > COMBOS
    }

    /** 重複を除いた後のコメント（`ChatHub.batches`）を渡す。[nowEpochMs] はいまの時刻。 */
    fun accept(events: List<ChatEvent>, nowEpochMs: Long) {
        for (event in events) {
            if (event.publishedAtMs < startedAtEpochMs - slackMs) continue
            // 端末より先の時刻が届いても、まだ来ていない区切りには入れない。
            val atMs = minOf(event.publishedAtMs, nowEpochMs) - startedAtEpochMs
            if (event is ChatEvent.Text || event is ChatEvent.Support) chat[slot(atMs)]++
            if (event is ChatEvent.Support) count(event)
        }
    }

    /** 保存してあった投げ銭・加入を足す。件数の移り変わりには入れない（[restore] の分に、もう入っている）。 */
    fun restore(event: ChatEvent.Support) {
        if (event.publishedAtMs >= startedAtEpochMs - slackMs) count(event)
    }

    /** 保存してあった1分を足す。 */
    fun restore(minute: ReactionMinute) {
        val atMs = minute.index * MINUTE_MS
        if (minute.chatCount > 0) chat[slot(atMs)] += minute.chatCount
        statistics(startedAtEpochMs + atMs, minute.viewersMax, minute.likesLast)
    }

    private fun count(event: ChatEvent.Support) {
        when (event) {
            is ChatEvent.SuperChat -> add(event.amount)
            is ChatEvent.SuperSticker -> add(event.amount)
            is ChatEvent.NewMember -> if (!event.isUpgrade) newMembers++
            is ChatEvent.MembershipGift -> giftedMembers += event.count
            is ChatEvent.Gift -> {
                val combo = event.comboCount.coerceAtLeast(1)
                val before = combos[event.id] ?: 0
                if (combo > before) {
                    combos[event.id] = combo
                    jewels += event.jewels.toLong() * (combo - before)
                }
            }
            is ChatEvent.MemberMilestone, is ChatEvent.MembershipGiftReceived -> Unit
        }
    }

    /** 読めた数。null は「分からない」なので、前の値を消さない。 */
    fun statistics(atEpochMs: Long, viewers: Long?, likes: Long?) {
        if (likes != null) this.likes = likes
        if (viewers == null) return
        val slot = slot(atEpochMs - startedAtEpochMs)
        this.viewers[slot] = maxOf(this.viewers[slot], viewers)
    }

    private fun add(amount: ChatAmount) {
        val before = money[amount.currency]
        // 通貨の種類は限られるが、壊れた応答で増え続けないように止める。
        if (before == null && money.size >= CURRENCIES) return
        money[amount.currency] = MoneyTotal(amount.currency, (before?.micros ?: 0) + amount.micros, (before?.count ?: 0) + 1)
    }

    private fun slot(atMs: Long): Int {
        // 端末の時計が飛ぶと、とんでもない先になる。まとめ直しを際限なく続けないように切る。
        val minute = (atMs.coerceIn(0, MAX_MS) / MINUTE_MS).toInt()
        while (minute / minutesPerSlot >= SLOTS) halve()
        return (minute / minutesPerSlot).also { used = maxOf(used, it + 1) }
    }

    /** 入りきらなくなったら、となりどうしをまとめて、きざみを倍にする。 */
    private fun halve() {
        for (i in 0 until SLOTS / 2) {
            chat[i] = chat[2 * i] + chat[2 * i + 1]
            viewers[i] = maxOf(viewers[2 * i], viewers[2 * i + 1])
        }
        chat.fill(0, SLOTS / 2)
        viewers.fill(NONE, SLOTS / 2)
        used = (used + 1) / 2
        minutesPerSlot *= 2
    }

    /** いままでの分。グラフは [MAX_POINTS] 点までに間引く。 */
    fun snapshot(): SessionInsights {
        val merge = maxOf(1, (used + MAX_POINTS - 1) / MAX_POINTS)
        val step = merge * minutesPerSlot * MINUTE_MS
        val groups = (0 until used).chunked(merge)
        return SessionInsights(
            stepMs = step,
            viewers = groups.mapIndexedNotNull { i, slots ->
                slots.maxOf { viewers[it] }.takeIf { it != NONE }?.let { InsightPoint(i * step, it) }
            },
            chat = groups.mapIndexedNotNull { i, slots ->
                slots.sumOf { chat[it] }.takeIf { it > 0 }?.let { InsightPoint(i * step, it) }
            },
            chatPeaks = peaks(),
            money = money.values.sortedByDescending { it.count },
            newMembers = newMembers,
            giftedMembers = giftedMembers,
            jewels = jewels,
            likes = likes,
        )
    }

    /** 多い順に3つ。近すぎるものは同じ盛り上がりとみなす。平らな配信で無理に選ばないように、平均の倍に届かないものは出さない。 */
    private fun peaks(): List<InsightPoint> {
        val total = (0 until used).sumOf { chat[it] }
        val floor = maxOf(PEAK_MIN, 2.0 * total / used.coerceAtLeast(1))
        val picked = ArrayList<Int>()
        for (slot in (0 until used).sortedWith(compareByDescending<Int> { chat[it] }.thenBy { it })) {
            if (chat[slot] < floor || picked.size == PEAKS) break
            if (picked.none { kotlin.math.abs(it - slot) * minutesPerSlot < PEAK_APART_MIN }) picked += slot
        }
        return picked.map { InsightPoint(it * minutesPerSlot * MINUTE_MS, chat[it]) }
    }

    private companion object {
        const val MINUTE_MS = 60_000L

        /** 1分きざみで24時間。それより長い配信は、きざみが倍になる。 */
        const val SLOTS = 1_440
        const val MAX_POINTS = 240
        const val MAX_MS = 30L * 24 * 60 * MINUTE_MS
        const val NONE = -1L
        const val COMBOS = 200
        const val CURRENCIES = 100
        const val PEAKS = 3
        const val PEAK_APART_MIN = 5
        const val PEAK_MIN = 5.0
    }
}
