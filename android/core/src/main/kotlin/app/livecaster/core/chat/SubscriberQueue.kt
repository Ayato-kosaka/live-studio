package app.livecaster.core.chat

import kotlinx.coroutines.channels.Channel

/**
 * 受け手1つぶんの渡し待ち。[offer] は待たないので、受け手が遅くても、入れる側とほかの受け手は止まらない。
 * [capacity] を超えたら古い普通のコメントから捨てる。投げ銭・加入・削除・追放は捨てない。
 */
internal class SubscriberQueue(private val capacity: Int) {
    private class Slot(var event: ChatEvent?)

    /** 捨てた場所は空のまま残し、溜まったらまとめて詰める（1件ごとに詰めると、溢れている間ずっと遅くなる）。 */
    private val slots = ArrayDeque<Slot>()
    private val texts = ArrayDeque<Slot>()
    private var live = 0
    private var missed = 0L
    private var oldestAtMs = 0L
    private val ready = Channel<Unit>(Channel.CONFLATED)

    fun offer(events: List<ChatEvent>, nowMs: Long) {
        if (events.isEmpty()) return
        synchronized(this) {
            if (live == 0) oldestAtMs = nowMs
            for (event in events) {
                val slot = Slot(event)
                slots.addLast(slot)
                if (event is ChatEvent.Text) texts.addLast(slot)
                live++
            }
            while (live > capacity && texts.isNotEmpty()) {
                texts.removeFirst().event = null
                live--
                missed++
            }
            if (slots.size > 2 * (live + COMPACT_SLACK)) slots.removeAll { it.event == null }
        }
        ready.trySend(Unit)
    }

    /** 溜まっている分を全部取り出す。無ければ届くまで待つ。[onLag] に、いちばん古い分が待った時間を渡す。 */
    suspend fun take(nowMs: () -> Long, onLag: (Long) -> Unit): ChatBatch {
        while (true) {
            val batch = synchronized(this) {
                if (live == 0) return@synchronized null
                val events = ArrayList<ChatEvent>(live)
                slots.forEach { slot -> slot.event?.let(events::add) }
                slots.clear()
                texts.clear()
                live = 0
                onLag(nowMs() - oldestAtMs)
                ChatBatch(events, missed).also { missed = 0 }
            }
            if (batch != null) return batch
            ready.receive()
        }
    }

    private companion object {
        const val COMPACT_SLACK = 1_024
    }
}
