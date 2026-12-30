package app.livecaster.core.chat

internal fun ChatEvent.authorOrNull(): ChatAuthor? = when (this) {
    is ChatEvent.Text -> author
    is ChatEvent.Support -> author
    else -> null
}

/**
 * 画面に出すコメントの選び方。間引くのは普通のコメントだけ。スレッドは [DefaultChatHub] が守る。
 *
 * 持つ数は、普通のコメントと、投げ銭・加入（[ChatEvent.Support]）で別に数える。いっしょに数えると、どちらかが多いときに
 * もう片方が押し出される。どちらにも上限があるので、何時間続けてもメモリは増えない（仕様6章）。
 *
 * 届いた分はいったん [pending] に置き、[tick] のたびに少しずつ画面へ移す。list で数百件がまとめて届いても、
 * 一瞬で流れ去らずに、次に届くまでの間へならして見せるため。
 */
internal class DisplayWindow(private val config: ChatHubConfig) {
    private val pending = ArrayDeque<ChatEvent>()
    private var pendingTexts = 0
    private var shown = ArrayList<ChatEvent>()
    private var changed = false

    var skippedTexts = 0L
        private set

    /** まだ画面へ移していない分があるか。 */
    val hasPending: Boolean get() = pending.isNotEmpty()

    /** [spreadMs] は、この分を画面へならす時間（次に届くまでの見込み）。 */
    fun add(events: List<ChatEvent>, spreadMs: Long) {
        for (event in events) {
            pending.addLast(event)
            if (event is ChatEvent.Text) pendingTexts++
        }
        dropOldest(pending, config.retainedSupport) { it is ChatEvent.Support }
        val ticks = (spreadMs / config.displayIntervalMs).coerceIn(MIN_SPREAD_TICKS, MAX_SPREAD_TICKS).toInt()
        val excess = pendingTexts - ticks * config.displayTextPerUpdate
        if (excess > 0) {
            dropOldestTexts(pending, excess)
            pendingTexts -= excess
            skippedTexts += excess
        }
    }

    /** 1回分を画面へ移す。画面が変わったら新しい一覧、変わらなければ null。 */
    fun tick(): List<ChatEvent>? {
        var texts = 0
        while (pending.isNotEmpty()) {
            if (pending.first() is ChatEvent.Text) {
                if (texts == config.displayTextPerUpdate) break
                texts++
                pendingTexts--
            }
            shown.add(pending.removeFirst())
            changed = true
        }
        if (!changed) return null
        changed = false
        dropOldest(shown, config.retainedEvents) { it !is ChatEvent.Support }
        dropOldest(shown, config.retainedSupport) { it is ChatEvent.Support }
        return ArrayList(shown)
    }

    fun find(eventId: String): ChatEvent? =
        shown.lastOrNull { it.id == eventId } ?: pending.lastOrNull { it.id == eventId }

    fun removeIf(predicate: (ChatEvent) -> Boolean) {
        if (shown.removeAll(predicate)) changed = true
        if (pending.removeAll(predicate)) pendingTexts = pending.count { it is ChatEvent.Text }
    }

    fun clear() {
        pending.clear()
        pendingTexts = 0
        shown.clear()
        skippedTexts = 0
        changed = true
    }

    /** [counted] に当たるものを、新しい順に [limit] 件だけ残す。 */
    private inline fun dropOldest(from: MutableList<ChatEvent>, limit: Int, crossinline counted: (ChatEvent) -> Boolean) {
        var left = from.count(counted) - limit
        if (left > 0) from.removeAll { counted(it) && left > 0 && left-- > 0 }
    }

    private fun dropOldestTexts(from: MutableList<ChatEvent>, count: Int) {
        var left = count
        from.removeAll { it is ChatEvent.Text && left > 0 && left-- > 0 }
    }

    private companion object {
        /** 1秒ぶん。 */
        const val MIN_SPREAD_TICKS = 4L

        /** 10秒ぶん。これより遅らせると、返事をしたいコメントが古くなる。 */
        const val MAX_SPREAD_TICKS = 40L
    }
}
