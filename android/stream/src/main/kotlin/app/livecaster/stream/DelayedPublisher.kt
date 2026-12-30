package app.livecaster.stream

import app.livecaster.core.Clock
import app.livecaster.core.control.NetworkInput
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoFormat
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** 遅延の進み。時刻は [Clock.monotonicMs]。 */
data class DelayProgress(
    /** 最初の絵を送り始める時刻。送り始めたら null。 */
    val firstSendAtMs: Long? = null,
    /** 溜めてあって、まだ送っていない長さ。 */
    val remainingMs: Long = 0,
)

/**
 * 決めた長さだけ遅らせて送る（F-30）。符号化済みのデータをメモリに溜め、時刻が来たものから [inner] に渡す。
 *
 * ```
 * onFrame → DelayLine（上限つき）→ 時刻が来たら inner（つなぎ直しは inner が行う）
 * ```
 *
 * - [start] で先に1回だけつないで閉じ、鍵と回線を確かめる。間違いに気づくのが、遅らせた後にならないようにするため。
 *   通ったら [PublishState.Live] になり、最初の絵の時刻が来る少し前に、もう一度つなぐ
 * - 切れているあいだは送らずに溜め、つながったら溜めた分の続きから送る
 * - 映像を作り直しても、送信を始め直さなくてよい。時刻は続きになる
 * - 終えるときは [drain] で残りを送り切るか、そのまま [stop] で捨てる
 */
class DelayedPublisher(
    private val inner: StreamPublisher,
    private val clock: Clock,
    private val delayMs: Long,
    private val maxBytes: Long,
    dispatcher: CoroutineDispatcher = Dispatchers.Default,
) : StreamPublisher {
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)

    /** 符号化のスレッドからも触る。中で待たないので、鍵を持つ時間は短い。 */
    private val lock = Any()
    private var line = DelayLine(delayMs, maxBytes)
    private var video: VideoFormat? = null
    private var audio: AudioFormat? = null
    private var accepting = false

    private val mutableState = MutableStateFlow<PublishState>(PublishState.Idle)
    private val mutableStats = MutableStateFlow(PublishStats(NetworkInput(clock.monotonicMs(), false, 0, 0, 0)))
    private val mutableKeyFrameRequests = MutableSharedFlow<Unit>(extraBufferCapacity = 1, onBufferOverflow = BufferOverflow.DROP_OLDEST)
    private val mutableProgress = MutableStateFlow(DelayProgress())
    override val state: StateFlow<PublishState> = mutableState.asStateFlow()
    override val stats: StateFlow<PublishStats> = mutableStats.asStateFlow()

    /** 頼むのは溜め始めるときだけ。[inner] が欲しがるキーフレームは、溜めた中にある（頼んでも、効くのは遅らせた後になる）。 */
    override val keyFrameRequests: Flow<Unit> = mutableKeyFrameRequests.asSharedFlow()

    /** 1秒ごとに更新する。 */
    val progress: StateFlow<DelayProgress> = mutableProgress.asStateFlow()

    private var job: Job? = null

    /** 鍵と回線を確かめ終えた時刻。 */
    private var checkedAtMs: Long? = null

    override fun onVideoFormat(format: VideoFormat) = synchronized(lock) { video = format }

    override fun onAudioFormat(format: AudioFormat) = synchronized(lock) { audio = format }

    override fun onFrame(frame: EncodedFrame) = synchronized(lock) {
        if (accepting) line.offer(frame, video, audio, clock.monotonicMs())
    }

    /** 送信をやめた（[PublishState.Failed]）後なら、溜めた分の続きから送り直す。 */
    @Synchronized
    override fun start(target: PublishTarget, policy: ReconnectPolicy) {
        check(scope.isActive) { "閉じた後は使えない" }
        check(mutableState.value is PublishState.Idle || mutableState.value is PublishState.Failed) { "既に始まっている" }
        val before = job
        if (mutableState.value is PublishState.Idle) {
            checkedAtMs = null
            synchronized(lock) { line = DelayLine(delayMs, maxBytes) }
        }
        mutableState.value = PublishState.Connecting
        job = scope.launch {
            before?.cancelAndJoin()
            run(target, policy)
        }
    }

    private suspend fun run(target: PublishTarget, policy: ReconnectPolicy) {
        val checkedAt = checkedAtMs ?: check(target, policy) ?: return
        checkedAtMs = checkedAt
        mutableState.value = PublishState.Live(checkedAt)
        while (synchronized(lock) { (line.firstDueAtMs ?: Long.MAX_VALUE) - CONNECT_EARLY_MS } > clock.monotonicMs()) {
            report(network = null)
            delay(REPORT_MS)
        }
        send(target, policy, checkedAt)
    }

    /** つながるかだけを確かめて閉じる。つながらなければ null。 */
    private suspend fun check(target: PublishTarget, policy: ReconnectPolicy): Long? {
        synchronized(lock) { video }?.let(inner::onVideoFormat)
        inner.start(target, policy)
        val reached = inner.state.first {
            if (it !is PublishState.Live) mutableState.value = it
            it is PublishState.Live || it is PublishState.Failed
        }
        if (reached is PublishState.Failed) return null
        inner.stop()
        synchronized(lock) { accepting = true }
        mutableKeyFrameRequests.tryEmit(Unit)
        return clock.monotonicMs()
    }

    private suspend fun send(target: PublishTarget, policy: ReconnectPolicy, checkedAt: Long) {
        var shownVideo: VideoFormat? = null
        var shownAudio: AudioFormat? = null
        var connectedAt: Long? = null
        var reportedAt = Long.MIN_VALUE
        synchronized(lock) { video }?.let(inner::onVideoFormat)
        inner.start(target, policy)
        while (true) {
            val now = clock.monotonicMs()
            val sending = inner.state.value
            if (sending is PublishState.Live && sending.sinceMs != connectedAt) {
                connectedAt = sending.sinceMs
                synchronized(lock) { line.restartFromKeyFrame(now) }
            }
            val network = inner.stats.value.network
            val due = synchronized(lock) { line.release(now, sending is PublishState.Live && network.queuedMs < MAX_INNER_QUEUE_MS) }
            for (item in due) {
                item.video?.takeIf { it !== shownVideo }?.let {
                    shownVideo = it
                    inner.onVideoFormat(it)
                }
                item.audio?.takeIf { it !== shownAudio }?.let {
                    shownAudio = it
                    inner.onAudioFormat(it)
                }
                inner.onFrame(item.frame)
            }
            mutableState.value = when (sending) {
                is PublishState.Live -> PublishState.Live(checkedAt, sending.reconnects)
                // 遅らせているあいだの、予定どおりのつなぎ直し。
                PublishState.Connecting, PublishState.Idle -> PublishState.Live(checkedAt)
                else -> sending
            }
            if (now - REPORT_MS >= reportedAt) {
                reportedAt = now
                report(network.copy(connected = sending is PublishState.Live))
            }
            if (sending is PublishState.Failed) return
            delay(TICK_MS)
        }
    }

    /** [network] は中の送信の数。まだ送り始めていなければ null。 */
    private fun report(network: NetworkInput?) {
        val now = clock.monotonicMs()
        val from = inner.stats.value
        synchronized(lock) {
            if (network == null) line.release(now, canSend = false)
            val lag = line.lagMs(now)
            val dropped = from.droppedVideoFrames + line.droppedVideo
            mutableStats.value = from.copy(
                network = NetworkInput(
                    atMs = now,
                    connected = network?.connected == true,
                    queuedMs = lateness(network, lag),
                    queuedBytes = network?.queuedBytes ?: 0,
                    sentKbps = network?.sentKbps ?: 0,
                    droppedVideoFrames = dropped,
                ),
                droppedVideoFrames = dropped,
            )
            mutableProgress.value = DelayProgress(line.firstDueAtMs?.takeIf { it > now }, line.remainingMs)
        }
    }

    /**
     * いま符号化しているものが、決めた時刻からどれだけ遅れて届くか。
     *
     * 送信待ちの長さをそのまま渡すと、ビットレートを下げてもそれが送信待ちに出るのは遅らせた後なので、自動制御が下限まで下げ続ける。
     * 溜めた分を今の速さで送り切るのにかかる時間から見積もれば、下げた効果がすぐに出る。
     */
    private fun lateness(network: NetworkInput?, lagMs: Long): Long {
        if (network == null) return 0
        val late = lagMs + network.queuedMs
        if (late < LATE_MS || network.sentKbps <= 0) return late
        return (late + line.bytes * 8 / network.sentKbps - line.remainingMs).coerceAtLeast(0)
    }

    override fun onNetworkChanged() = inner.onNetworkChanged()

    /**
     * 新しい分を足すのをやめ、溜めた分を送り切るまで待つ。途中でやめるには、呼んだコルーチンを止めて [stop] を呼ぶ。
     * 切れたままなど、溜めた長さより [DRAIN_GRACE_MS] を超えて長くかかるときは、あきらめて返る。
     */
    suspend fun drain() {
        val remaining = synchronized(lock) {
            accepting = false
            line.remainingMs
        }
        withTimeoutOrNull(remaining + DRAIN_GRACE_MS) {
            while (synchronized(lock) { !line.isEmpty } && mutableState.value !is PublishState.Idle) delay(DRAIN_POLL_MS)
        }
    }

    override suspend fun stop() {
        val current = synchronized(this) { job }
        synchronized(lock) {
            accepting = false
            line.clear()
        }
        withContext(NonCancellable) {
            current?.cancelAndJoin()
            inner.stop()
            checkedAtMs = null
            mutableStats.value = inner.stats.value
            mutableProgress.value = DelayProgress()
            mutableState.value = PublishState.Idle
        }
    }

    @Synchronized
    override fun close() {
        synchronized(lock) {
            accepting = false
            line.clear()
        }
        scope.cancel()
        inner.close()
        mutableState.value = PublishState.Idle
    }

    companion object {
        const val DRAIN_GRACE_MS = 60_000L

        /** 溜めた分を順に渡す間隔。1〜2コマごと。 */
        private const val TICK_MS = 40L
        private const val REPORT_MS = 1_000L

        /** 最初の絵の時刻に間に合うように、つなぎ始める早さ。 */
        private const val CONNECT_EARLY_MS = 5_000L

        /** 中の送信待ちが映像を捨て始める長さ（3秒）より、十分に手前で渡すのを止める。 */
        private const val MAX_INNER_QUEUE_MS = 1_000L

        /** 渡す間隔とキーフレームの大きさによる揺れを、遅れとみなさない。 */
        private const val LATE_MS = 500L
        private const val DRAIN_POLL_MS = 100L

        /** 決めた遅れのほかに溜められるようにしておく長さ。切れているあいだの分。 */
        private const val SPARE_MS = 15_000L

        /** [maxBytes] に収まる、いちばん高いビットレート（映像と音の合計）。 */
        fun maxKbps(delayMs: Long, maxBytes: Long): Int = (maxBytes * 8 / (delayMs + SPARE_MS)).coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
    }
}
