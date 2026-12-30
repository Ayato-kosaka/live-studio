package app.livecaster.fakeyt

import app.livecaster.core.chat.ChatEvent
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * 1つの配信のコメント。続きの位置は通し番号で、古い分は [keep] 件だけ残して捨てる
 * （負荷試験で30万件を流しても、擬似サーバーの側でメモリが増え続けないように）。
 */
internal class ChatRoom(val id: String, private val ownerChannelId: String, private val keep: Int) {
    class Slice(val items: List<String>, val next: Long)

    private val lock = ReentrantLock()
    private val changed = lock.newCondition()
    private val log = ArrayDeque<String>()
    private var first = 0L
    private val ids = LinkedHashSet<String>()
    private var ended = false
    private var poll: String? = null

    /** 続きの位置として渡せる範囲の終わり。 */
    val end: Long get() = lock.withLock { first + log.size }

    val isEnded: Boolean get() = lock.withLock { ended }

    val activePoll: String? get() = lock.withLock { poll }

    fun post(events: List<ChatEvent>) = lock.withLock {
        for (event in events) {
            val json = ApiJson.message(event, id, ownerChannelId).toString()
            log.addLast(json)
            ids += event.id
            if (event is ChatEvent.Poll) poll = json.takeIf { event.isOpen }
        }
        while (log.size > keep) {
            log.removeFirst()
            first++
        }
        while (ids.size > keep) ids.remove(ids.first())
        changed.signalAll()
    }

    fun has(messageId: String): Boolean = lock.withLock { messageId in ids }

    fun end() = lock.withLock {
        ended = true
        changed.signalAll()
    }

    /** もう捨てた位置・まだ無い位置なら null。 */
    fun read(from: Long, max: Int): Slice? = lock.withLock {
        if (from !in first..first + log.size) return null
        val start = (from - first).toInt()
        val items = log.subList(start, minOf(log.size, start + max)).toList()
        Slice(items, from + items.size)
    }

    /** 先頭から開いたときの位置。直近 [history] 件の手前。 */
    fun recent(history: Int): Long = lock.withLock { maxOf(first, first + log.size - history) }

    /** [before] だけ戻った位置。捨てた分までは戻らない。 */
    fun rewind(position: Long, before: Int): Long = lock.withLock { maxOf(first, position - before) }

    /** [position] より先が届くか、終わるか、[untilNs] になるまで待つ。 */
    fun await(position: Long, untilNs: Long): Unit = lock.withLock {
        while (first + log.size <= position && !ended) {
            val leftNs = untilNs - System.nanoTime()
            if (leftNs <= 0) return
            changed.await(leftNs, TimeUnit.NANOSECONDS)
        }
    }
}
