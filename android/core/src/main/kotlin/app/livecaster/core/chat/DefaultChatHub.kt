package app.livecaster.core.chat

import app.livecaster.core.Clock
import app.livecaster.core.youtube.QuotaLedger
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.launch
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicLong
import kotlin.random.Random

/**
 * [ChatHub] の実装。アプリで1つだけ作る。
 *
 * - [scope] は配信のあいだ生きるもの（画面のものではない）。取り消すと、取得も画面の更新も止まる
 * - [stop]・割り当て切れ・認可切れのあと、同じ liveChatId で [start] すると、数も重複の記憶も続きから始まる。
 *   受け手に同じ投げ銭を二度渡さないため
 * - 最初に開いたときは、YouTube が直近の履歴（75件までと、上に固定中の投げ銭）を返す。それも受け手に渡る。
 *   通知を鳴らす受け手は、[ChatEvent.publishedAtMs] を見て、始める前の分を鳴らさないこと
 */
class DefaultChatHub(
    private val scope: CoroutineScope,
    private val clock: Clock,
    private val quota: QuotaLedger,
    private val stream: ChatSource,
    private val poll: ChatSource,
    private val config: ChatHubConfig = ChatHubConfig(),
    private val pacer: QuotaPacer = QuotaPacer(),
    private val random: Random = Random.Default,
) : ChatHub {
    init {
        require(stream.kind == ChatSource.Kind.STREAM && poll.kind == ChatSource.Kind.POLL)
    }

    /** 1つの liveChatId ぶんの取得。 */
    private inner class Session(val liveChatId: String) : ChatFetcher.Listener {
        val fetcher = ChatFetcher(liveChatId, stream, poll, quota, clock, pacer, random, this)
        var job: Job? = null

        override fun onStatus(connection: ChatConnection, kind: ChatSource.Kind, intervalMs: Long) =
            ifCurrent(this) { setConnection(connection, kind, intervalMs) }

        override fun onPage(page: ChatPage) = ifCurrent(this) { ingest(page) }
    }

    // ここから下の変数は、全部 lock の中で触る。
    private val lock = Any()
    private var session: Session? = null
    private val window = DisplayWindow(config)
    private val seen = RecentKeys(config.dedupeWindow)

    /** 投げ銭・加入の記憶は別に持つ。固定中の投げ銭は何時間たっても開き直しで再び届くので、普通のコメントに押し出されると二度鳴る。 */
    private val seenSupport = RecentKeys(minOf(config.dedupeWindow, SUPPORT_MEMORY))
    private val removedIds = RecentKeys(REMOVED_MEMORY)

    /** 追放した人と、いつまでに投稿した分を隠すか（壁時計のミリ秒）。 */
    private val blockedUntilMs = HashMap<String, Long>()
    private var counts = ChatHubState()

    private val subscribers = CopyOnWriteArrayList<SubscriberQueue>()
    private val maxLagMs = AtomicLong(NO_LAG)

    private val _state = MutableStateFlow(ChatHubState())
    override val state: StateFlow<ChatHubState> = _state.asStateFlow()

    private val _display = MutableStateFlow(ChatDisplay())
    override val display: StateFlow<ChatDisplay> = _display.asStateFlow()

    private val _pinned = MutableStateFlow<ChatEvent?>(null)
    override val pinned: StateFlow<ChatEvent?> = _pinned.asStateFlow()

    private val _hidden = MutableStateFlow<List<ChatAuthor>>(emptyList())
    override val hidden: StateFlow<List<ChatAuthor>> = _hidden.asStateFlow()

    /** 画面に出すものが変わった印。続けて変わっても1つにまとまる。 */
    private val dirty = Channel<Unit>(Channel.CONFLATED)

    init {
        scope.launch {
            for (signal in dirty) {
                if (publish()) dirty.trySend(Unit)
                delay(config.displayIntervalMs)
            }
        }
    }

    override fun batches(subscriber: String): Flow<ChatBatch> = flow {
        val queue = SubscriberQueue(config.subscriberCapacity)
        subscribers += queue
        try {
            while (true) {
                emit(queue.take(clock::monotonicMs) { lag -> maxLagMs.accumulateAndGet(lag, ::maxOf) })
            }
        } finally {
            subscribers -= queue
        }
    }

    /**
     * 前に呼んでから今までの、届いてから受け手が受け取るまでの遅れの最大。1件も渡していなければ null。
     * 1秒ごとの計測（`MetricSample.chatLagMs`）に入れる。
     */
    fun takeMaxDeliveryLagMs(): Long? = maxLagMs.getAndSet(NO_LAG).takeIf { it != NO_LAG }

    override fun start(liveChatId: String, earlier: EarlierSupport) {
        synchronized(lock) {
            val before = session
            if (before?.liveChatId == liveChatId) {
                if (before.job?.isActive == true) return
                launchIn(before)
                return
            }
            before?.job?.cancel()
            seen.clear()
            seenSupport.clear()
            removedIds.clear()
            blockedUntilMs.clear()
            window.clear()
            counts = ChatHubState()
            _pinned.value = null
            _hidden.value = emptyList()
            restore(earlier)
            Session(liveChatId).also {
                session = it
                launchIn(it)
            }
        }
        dirty.trySend(Unit)
    }

    /** 前の回の分を「もう受け取った」にして、一覧に戻す。 */
    private fun restore(earlier: EarlierSupport) {
        for (event in earlier.events) {
            seenSupport.add(event.dedupeKey)
            // 連打の途中の回数も、先頭から開き直すと届く。
            if (event is ChatEvent.Gift) for (combo in 1 until event.comboCount.coerceAtMost(COMBO_MEMORY)) seenSupport.add(event.copy(comboCount = combo).dedupeKey)
        }
        earlier.removedIds.forEach(removedIds::add)
        window.add(earlier.events.filter { it.id !in earlier.removedIds }, spreadMs = 0)
    }

    private fun launchIn(target: Session) {
        setConnection(ChatConnection.CONNECTING, counts.sourceKind, 0)
        val previous = target.job
        target.job = scope.launch {
            // 続きの位置を2つの取得が同時に触らないように、前のが片づくのを待つ。
            previous?.join()
            val reason = target.fetcher.run()
            ifCurrent(target) { setConnection(reason, counts.sourceKind, 0) }
        }
    }

    override fun stop() {
        synchronized(lock) {
            session?.job?.cancel()
            setConnection(ChatConnection.STOPPED, counts.sourceKind, 0)
        }
    }

    override fun pin(eventId: String): Boolean = synchronized(lock) {
        val event = window.find(eventId) ?: return false
        _pinned.value = event
        true
    }

    override fun unpin() {
        synchronized(lock) { _pinned.value = null }
    }

    override fun removeLocally(eventId: String) {
        synchronized(lock) { removeEvent(eventId) }
        dirty.trySend(Unit)
    }

    override fun removeAuthorLocally(channelId: String) {
        // 期限を付けずに隠すと、YouTube からの知らせの方が先に届いていたとき、解除した後もずっと隠れる。
        synchronized(lock) { blockAuthor(channelId, clock.epochMs()) }
        dirty.trySend(Unit)
    }

    override fun hideAuthor(author: ChatAuthor) {
        synchronized(lock) {
            _hidden.value = listOf(author) + _hidden.value.filter { it.channelId != author.channelId }
            window.removeIf { isHidden(it) }
            if (_pinned.value?.let(::isHidden) == true) _pinned.value = null
        }
        dirty.trySend(Unit)
    }

    override fun showAuthor(channelId: String) {
        synchronized(lock) { _hidden.value = _hidden.value.filter { it.channelId != channelId } }
    }

    /** 止めた・別の配信に替えた後に届いた古い分を捨てる。 */
    private inline fun ifCurrent(from: Session, action: () -> Unit) {
        synchronized(lock) {
            if (session === from && from.job?.isCancelled != true) action()
        }
    }

    private fun ingest(page: ChatPage) {
        val fresh = page.events.filter { event ->
            (if (event is ChatEvent.Support) seenSupport else seen).add(event.dedupeKey)
        }
        val now = clock.monotonicMs()
        for (queue in subscribers) queue.offer(fresh, now)

        val visible = ArrayList<ChatEvent>(fresh.size)
        for (event in fresh) {
            when (event) {
                is ChatEvent.Deleted -> {
                    visible.removeAll { it.id == event.id }
                    removeEvent(event.id)
                }
                is ChatEvent.UserBanned -> {
                    visible.removeAll { it.authorOrNull()?.channelId == event.bannedChannelId }
                    // 追放中は投稿できないので、追放より後の投稿が届いたら、時間切れか解除で戻ってきた人。隠し続けない。
                    blockAuthor(event.bannedChannelId, event.publishedAtMs)
                }
                else -> if (event.id !in removedIds && !isBlocked(event) && !isHidden(event)) visible += event
            }
        }
        window.add(visible, page.pollingIntervalMs ?: 0)
        counts = counts.copy(
            received = counts.received + fresh.size,
            receivedSupport = counts.receivedSupport + fresh.count { it is ChatEvent.Support },
            duplicates = counts.duplicates + page.events.size - fresh.size,
        )
        dirty.trySend(Unit)
    }

    private fun isBlocked(event: ChatEvent): Boolean {
        val until = event.authorOrNull()?.let { blockedUntilMs[it.channelId] } ?: return false
        return event.publishedAtMs <= until
    }

    private fun isHidden(event: ChatEvent): Boolean {
        val hidden = _hidden.value
        if (hidden.isEmpty()) return false
        val id = event.authorOrNull()?.channelId ?: return false
        return hidden.any { it.channelId == id }
    }

    private fun removeEvent(eventId: String) {
        removedIds.add(eventId)
        window.removeIf { it.id == eventId }
        if (_pinned.value?.id == eventId) _pinned.value = null
    }

    private fun blockAuthor(channelId: String, untilMs: Long) {
        blockedUntilMs[channelId] = untilMs
        window.removeIf { isBlocked(it) }
        if (_pinned.value?.let(::isBlocked) == true) _pinned.value = null
    }

    /** つながり方の変化はすぐ知らせる。件数だけの変化は [publish] にまとめる。 */
    private fun setConnection(connection: ChatConnection, kind: ChatSource.Kind?, intervalMs: Long) {
        counts = counts.copy(
            connection = connection,
            sourceKind = kind,
            currentIntervalMs = intervalMs,
            quotaRemaining = quota.remaining(),
        )
        val shown = _state.value
        if (shown.connection != connection || shown.sourceKind != kind) _state.value = counts else dirty.trySend(Unit)
    }

    /** 画面に出す値をまとめて更新する。まだ出し切れていなければ true。 */
    private fun publish(): Boolean = synchronized(lock) {
        val events = window.tick()
        val before = _display.value
        if (events != null || before.skippedTexts != window.skippedTexts) {
            _display.value = ChatDisplay(events ?: before.events, window.skippedTexts)
        }
        _state.value = counts
        window.hasPending
    }

    private companion object {
        const val REMOVED_MEMORY = 5_000

        /** 投げ銭・加入は普通のコメントよりずっと少ない。普通のコメントと同じ5万件にすると、1日では埋まらず、終わりまで増え続ける。 */
        const val SUPPORT_MEMORY = 10_000

        /** 前の回のギフト1つについて、覚え直す連打の数。 */
        const val COMBO_MEMORY = 100
        const val NO_LAG = -1L
    }
}
