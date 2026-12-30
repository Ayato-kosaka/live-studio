package app.livecaster.stream

import app.livecaster.core.Clock
import app.livecaster.core.control.NetworkInput
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.stream.rtmp.PublishException
import app.livecaster.stream.rtmp.RtmpLink
import app.livecaster.stream.rtmp.toPublishException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.atomic.AtomicLong
import javax.net.ssl.SSLSocketFactory
import kotlin.coroutines.coroutineContext
import kotlin.random.Random

/**
 * RTMP(S) で送る [StreamPublisher]。
 *
 * ```
 * onFrame → SendQueue（待たない・古い映像を捨てる）→ 送るコルーチン → RtmpLink（接続1本）
 *                                                     └ 切れたら Backoff の間隔でつなぎ直す
 * ```
 */
class RtmpStreamPublisher internal constructor(
    private val clock: Clock,
    private val dispatcher: CoroutineDispatcher,
    private val links: PublishLinkFactory,
    private val random: Random,
    limits: QueueLimits,
) : StreamPublisher {
    /** 証明書の確認は、OS の決まり（信頼する認証局の一覧）に任せる。 */
    constructor(clock: Clock) : this(
        clock = clock,
        dispatcher = Dispatchers.IO,
        links = rtmpLinks(clock, SSLSocketFactory.getDefault() as SSLSocketFactory),
        random = Random.Default,
        limits = QueueLimits(),
    )

    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val queue = SendQueue(limits)
    private val bytesSent = AtomicLong()

    /** 回線が変わった回数。待っている側は、自分が見始めた後に増えたかだけを見る。 */
    private val networkChanges = MutableStateFlow(0L)

    private val mutableState = MutableStateFlow<PublishState>(PublishState.Idle)
    private val mutableStats = MutableStateFlow(PublishStats(NetworkInput(clock.monotonicMs(), false, 0, 0, 0)))
    private val mutableKeyFrameRequests =
        MutableSharedFlow<Unit>(extraBufferCapacity = 1, onBufferOverflow = BufferOverflow.DROP_OLDEST)

    override val state: StateFlow<PublishState> = mutableState.asStateFlow()
    override val stats: StateFlow<PublishStats> = mutableStats.asStateFlow()
    override val keyFrameRequests: Flow<Unit> = mutableKeyFrameRequests.asSharedFlow()

    private var job: Job? = null

    @Volatile private var stopping = false

    override fun onVideoFormat(format: VideoFormat) = queue.setVideoFormat(format)

    override fun onAudioFormat(format: AudioFormat) = queue.setAudioFormat(format)

    override fun onFrame(frame: EncodedFrame) {
        if (queue.offer(frame)) mutableKeyFrameRequests.tryEmit(Unit)
    }

    @Synchronized
    override fun start(target: PublishTarget, policy: ReconnectPolicy) {
        check(scope.isActive) { "閉じた後は使えない" }
        check(mutableState.value is PublishState.Idle || mutableState.value is PublishState.Failed) { "既に始まっている" }
        job?.cancel()
        stopping = false
        bytesSent.set(0)
        queue.reset()
        mutableState.value = PublishState.Connecting
        report(sentKbps = 0, connected = false)
        job = scope.launch {
            val ticker = launch { reportEverySecond() }
            val end = Session(target, policy).run()
            ticker.cancelAndJoin()
            queue.pause()
            report(sentKbps = 0, connected = false)
            if (end != null) mutableState.value = PublishState.Failed(end)
        }
    }

    override fun onNetworkChanged() = networkChanges.update { it + 1 }

    override suspend fun stop() {
        val current = synchronized(this) {
            stopping = true
            queue.close()
            job
        }
        // 呼んだ側が途中でやめても、接続を残したままにしない。待つ長さには上限がある。
        withContext(NonCancellable) {
            if (mutableState.value is PublishState.Live) withTimeoutOrNull(FLUSH_MS) { current?.join() }
            current?.cancelAndJoin()
            queue.pause()
            val last = mutableStats.value
            mutableStats.value = last.copy(
                network = last.network.copy(connected = false, queuedMs = 0, queuedBytes = 0, sentKbps = 0),
                bytesSent = bytesSent.get(),
            )
            synchronized(this@RtmpStreamPublisher) {
                // 待っているあいだに次の配信が始まっていたら、その状態を消さない。
                if (job === current) mutableState.value = PublishState.Idle
            }
        }
    }

    @Synchronized
    override fun close() {
        stopping = true
        queue.close()
        queue.pause()
        scope.cancel()
        mutableState.value = PublishState.Idle
    }

    private suspend fun reportEverySecond() {
        var lastBytes = 0L
        var lastAtMs = clock.monotonicMs()
        while (true) {
            delay(1_000)
            val now = clock.monotonicMs()
            val total = bytesSent.get()
            val kbps = (total - lastBytes) * 8 / (now - lastAtMs).coerceAtLeast(1)
            lastBytes = total
            lastAtMs = now
            report(kbps.toInt(), connected = mutableState.value is PublishState.Live)
            // 頼んだことが符号化器に届かなかったときのために、来るまで頼み続ける。
            if (queue.needsKeyFrame) mutableKeyFrameRequests.tryEmit(Unit)
        }
    }

    private fun report(sentKbps: Int, connected: Boolean) {
        val size = queue.size()
        val dropped = queue.droppedVideo
        mutableStats.value = PublishStats(
            network = NetworkInput(clock.monotonicMs(), connected, size.ms, size.bytes, sentKbps, dropped),
            bytesSent = bytesSent.get(),
            droppedVideoFrames = dropped,
            droppedAudioFrames = queue.droppedAudio,
        )
    }

    /** 配信1回。つなぎ直しをまたいで続くもの（時刻・回数・間隔）をここに持つ。 */
    private inner class Session(private val target: PublishTarget, private val policy: ReconnectPolicy) {
        private val timeline = Timeline()
        private val backoff = Backoff(policy, random)
        private var everLive = false
        private var reconnects = 0
        private var lostAtMs: Long? = null
        private var attempt = 0

        /** 終わるまで続ける。利用者が終えたら null、続けられなくなったら理由を返す。 */
        suspend fun run(): PublishFailure? {
            while (true) {
                val changesAtStart = networkChanges.value
                val failure = connectOnce(changesAtStart) ?: return null
                if (stopping) return null
                if (!everLive && failure == PublishFailure.REJECTED) return failure

                val lostAt = lostAtMs ?: clock.monotonicMs().also { lostAtMs = it }
                var wait = backoff.nextDelayMs()
                if (policy.giveUpAfterMs != null) {
                    val left = lostAt + policy.giveUpAfterMs - clock.monotonicMs()
                    if (left <= 0) return PublishFailure.GAVE_UP
                    wait = minOf(wait, left)
                }
                attempt++
                val nextAt = clock.monotonicMs() + wait
                mutableState.value = PublishState.Reconnecting(lostAt, attempt, nextAt, failure)
                val changed = withTimeoutOrNull(wait) { networkChanges.first { it != changesAtStart } }
                // 回線が変わったら、前の回線で延びた間隔は当てにならない。
                if (changed != null) backoff.reset()
                mutableState.value = PublishState.Reconnecting(lostAt, attempt, null, failure)
            }
        }

        /** 1回つなぎ、切れるまで送る。利用者が終えたら null。 */
        private suspend fun connectOnce(changesAtStart: Long): PublishFailure? {
            val link = links.create { bytesSent.addAndGet(it.toLong()) }
            var liveSinceMs: Long? = null
            try {
                open(link, changesAtStart)
                if (everLive) reconnects++
                everLive = true
                queue.resume()
                mutableKeyFrameRequests.tryEmit(Unit)
                val now = clock.monotonicMs()
                liveSinceMs = now
                mutableState.value = PublishState.Live(now, reconnects)
                stayLive(link, changesAtStart)
                return null
            } catch (e: Exception) {
                coroutineContext.ensureActive()
                return e.toPublishException().failure
            } finally {
                queue.pause()
                link.abort()
                // つながってすぐ切れるのをくり返す相手には、間隔を延ばし続ける。しばらく送れていたら、新しい切断として数え直す。
                if (liveSinceMs != null && clock.monotonicMs() - liveSinceMs >= STABLE_MS) {
                    lostAtMs = null
                    attempt = 0
                    backoff.reset()
                }
            }
        }

        /**
         * 名前を引くのは途中でやめさせられず、圏外では何十秒も返らないことがある。
         * だから別に走らせ、時間切れや終了のときは結果を待たずに手放す。
         */
        private suspend fun open(link: PublishLink, changesAtStart: Long) = coroutineScope {
            val opening = scope.async { link.open(target, queue.codec) }
            val hurry = launch {
                networkChanges.first { it != changesAtStart }
                delay(HURRY_MS)
                throw PublishException(PublishFailure.NETWORK, "network-changed")
            }
            withTimeoutOrNull(OPEN_TIMEOUT_MS) {
                opening.await()
                true
            } ?: throw PublishException(PublishFailure.NETWORK, "timeout")
            hurry.cancel()
        }

        private suspend fun stayLive(link: PublishLink, changesAtStart: Long) = coroutineScope {
            // 書き込みと読み取りは待ちっぱなしになる。この接続をやめるときは、接続を閉じて起こす。
            launch(start = CoroutineStart.UNDISPATCHED) {
                try {
                    awaitCancellation()
                } finally {
                    link.abort()
                }
            }
            val reader = launch { link.readUntilClosed() }
            launch { watch(link, changesAtStart) }

            pump(link)
            link.finish()
            // 相手が受け取り終えて閉じるのを待つ。先に閉じると、送った最後の分が捨てられることがある。
            withTimeoutOrNull(CLOSE_WAIT_MS) { reader.join() }
            coroutineContext.cancelChildren()
        }

        /** 順に送る。終わりの合図の後、出し切ったら返る。 */
        private suspend fun pump(link: PublishLink) {
            var video: VideoFormat? = null
            var audio: AudioFormat? = null
            while (true) {
                val item = queue.take() ?: return
                val frame = item.frame
                val atMs = timeline.map(frame.kind, frame.ptsUs, clock.monotonicMs())
                val newVideo = item.video.takeIf { frame.kind == EncodedFrame.Kind.VIDEO && it !== video }
                val newAudio = item.audio.takeIf { it !== audio }
                if (newVideo != null || newAudio != null) {
                    video = newVideo ?: video
                    audio = newAudio ?: audio
                    link.sendFormats(video, audio, newVideo, newAudio, atMs)
                }
                link.sendFrame(frame, video?.codec ?: VideoCodec.H264, atMs)
                queue.sent()
            }
        }

        /** 切れたと知らせてこない切れ方を見つける。圏外になっても、書き込みは詰まるだけで失敗しない。 */
        private suspend fun watch(link: PublishLink, changesAtStart: Long) {
            var seenChanges = changesAtStart
            var hurryUntilMs = Long.MIN_VALUE
            while (true) {
                withTimeoutOrNull(WATCH_MS) { networkChanges.first { it != seenChanges } }
                val now = clock.monotonicMs()
                if (networkChanges.value != seenChanges) {
                    seenChanges = networkChanges.value
                    if (link.isGone()) throw PublishException(PublishFailure.NETWORK, "address-gone")
                    // 前の回線がまだ使えることもあるので、すぐには切らない。しばらくのあいだ、詰まりを厳しく見る。
                    hurryUntilMs = now + HURRY_WINDOW_MS
                }
                val limit = if (now < hurryUntilMs) HURRY_MS else BLOCKED_MS
                if (link.blockedMs() >= limit) throw PublishException(PublishFailure.NETWORK, "blocked")
                if (queue.isAudioTooLate) throw PublishException(PublishFailure.NETWORK, "too-slow")
            }
        }
    }

    internal companion object {
        /** 1回の接続を待つ長さ。細い回線での暗号化の握手まで入る。 */
        const val OPEN_TIMEOUT_MS = 15_000L

        /** 書き込みがこれだけ少しも進まなければ、切れたとみなす。 */
        const val BLOCKED_MS = 8_000L
        const val HURRY_MS = 3_000L
        const val HURRY_WINDOW_MS = 30_000L
        const val STABLE_MS = 10_000L
        const val WATCH_MS = 500L

        /** 終了のとき、残りを送り切るまで待つ長さ。 */
        const val FLUSH_MS = 3_000L
        const val CLOSE_WAIT_MS = 1_000L

        fun rtmpLinks(clock: Clock, tls: SSLSocketFactory) =
            PublishLinkFactory { onBytesSent -> RtmpLink(clock, tls, onBytesSent) }
    }
}
