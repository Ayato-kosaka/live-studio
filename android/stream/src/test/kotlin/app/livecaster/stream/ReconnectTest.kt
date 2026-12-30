package app.livecaster.stream

import app.livecaster.core.Clock
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.core.youtube.Secret
import app.livecaster.stream.rtmp.PublishException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.advanceTimeBy
import org.junit.Test
import kotlin.random.Random
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

/** つなぎ直しの判断を、仮の接続と仮の時計で見る（本物の通信は e2e の試験）。 */
@OptIn(ExperimentalCoroutinesApi::class)
class ReconnectTest {
    /** 起きることを外から決められる接続。 */
    private inner class FakeLink(private val scope: TestScope) : PublishLink {
        val openedAt = scope.currentTime
        val lost = CompletableDeferred<PublishFailure>()
        val sent = mutableListOf<Pair<EncodedFrame, Long>>()
        val formats = mutableListOf<VideoFormat?>()
        var finished = false
        var aborted = false
        var stuckSince: Long? = null
        var gone = false

        override suspend fun open(target: PublishTarget, codec: VideoCodec) {
            onOpen(this)
        }

        override suspend fun sendFormats(
            video: VideoFormat?,
            audio: AudioFormat?,
            newVideo: VideoFormat?,
            newAudio: AudioFormat?,
            timestampMs: Long,
        ) {
            formats += newVideo
        }

        override suspend fun sendFrame(frame: EncodedFrame, codec: VideoCodec, timestampMs: Long) {
            if (stuckSince != null) awaitCancellation()
            sent += frame to timestampMs
        }

        override suspend fun readUntilClosed() {
            throw PublishException(lost.await(), "test")
        }

        override suspend fun finish() {
            finished = true
        }

        override fun blockedMs() = stuckSince?.let { scope.currentTime - it } ?: 0

        override fun isGone() = gone

        override fun abort() {
            aborted = true
        }
    }

    private val links = mutableListOf<FakeLink>()
    private var onOpen: suspend (FakeLink) -> Unit = {}
    private val target = PublishTarget("rtmp://127.0.0.1/live2", Secret("k"))
    private val noJitter = ReconnectPolicy(jitter = 0.0)

    private fun test(block: suspend TestScope.(RtmpStreamPublisher) -> Unit) = runTest {
        val clock = object : Clock {
            override fun monotonicMs() = currentTime

            override fun epochMs() = currentTime
        }
        val publisher = RtmpStreamPublisher(
            clock,
            StandardTestDispatcher(testScheduler),
            { FakeLink(this).also(links::add) },
            Random(1),
            QueueLimits(),
        )
        publisher.onVideoFormat(videoFormat())
        publisher.onAudioFormat(audioFormat())
        try {
            block(publisher)
        } finally {
            publisher.close()
        }
    }

    private fun refuse(failure: PublishFailure = PublishFailure.NETWORK): suspend (FakeLink) -> Unit =
        { throw PublishException(failure, "test") }

    @Test
    fun 三十分の圏外でもあきらめず_間隔を延ばしながら同じ配信に戻る() = test { publisher ->
        publisher.start(target, noJitter)
        advanceTimeBy(20_000)
        onOpen = refuse()
        links.last().lost.complete(PublishFailure.NETWORK)
        runCurrent()
        assertEquals(
            PublishState.Reconnecting(20_000, 1, 21_000, PublishFailure.NETWORK),
            publisher.state.value,
        )
        advanceTimeBy(30 * 60_000)
        val gaps = links.drop(1).map { it.openedAt }.zipWithNext { a, b -> b - a }
        assertEquals(listOf(2_000L, 4_000, 8_000, 16_000, 30_000, 30_000), gaps.take(6))
        assertTrue(gaps.all { it <= 30_000 }, "戻った後、長くても30秒で気づく")
        onOpen = {}
        advanceTimeBy(30_001)
        val live = assertIs<PublishState.Live>(publisher.state.value)
        assertEquals(1, live.reconnects)
        assertTrue(links.dropLast(1).all { it.aborted }, "古い接続を残さない")
    }

    @Test
    fun 上限を付けたら_過ぎたところであきらめる() = test { publisher ->
        publisher.start(target, noJitter.copy(giveUpAfterMs = 600_000))
        runCurrent()
        onOpen = refuse()
        links.last().lost.complete(PublishFailure.NETWORK)
        advanceTimeBy(599_000)
        assertIs<PublishState.Reconnecting>(publisher.state.value)
        advanceTimeBy(2_000)
        assertEquals(PublishState.Failed(PublishFailure.GAVE_UP), publisher.state.value)
        onOpen = {}
        publisher.start(target)
        runCurrent()
        assertIs<PublishState.Live>(publisher.state.value)
    }

    @Test
    fun 最初に断られたら知らせて止まり_配信中に断られたらつなぎ直す() = test { publisher ->
        onOpen = refuse(PublishFailure.REJECTED)
        publisher.start(target, noJitter)
        runCurrent()
        assertEquals(PublishState.Failed(PublishFailure.REJECTED), publisher.state.value)
        advanceTimeBy(120_000)
        assertEquals(1, links.size)

        onOpen = {}
        publisher.start(target, noJitter)
        runCurrent()
        onOpen = refuse(PublishFailure.REJECTED)
        links.last().lost.complete(PublishFailure.NETWORK)
        advanceTimeBy(60_000)
        assertEquals(PublishFailure.REJECTED, assertIs<PublishState.Reconnecting>(publisher.state.value).cause)
    }

    @Test
    fun 最初の接続が圏外や証明書のせいで失敗しても_続ける() = test { publisher ->
        onOpen = refuse(PublishFailure.TLS)
        publisher.start(target, noJitter)
        runCurrent()
        assertEquals(PublishFailure.TLS, assertIs<PublishState.Reconnecting>(publisher.state.value).cause)
        onOpen = {}
        advanceTimeBy(1_001)
        assertEquals(PublishState.Live(1_000, reconnects = 0), publisher.state.value)
    }

    @Test
    fun 回線が変わったら待ち時間を飛ばしてすぐ試し_間隔も最初に戻す() = test { publisher ->
        publisher.start(target, noJitter)
        runCurrent()
        onOpen = refuse()
        links.last().lost.complete(PublishFailure.NETWORK)
        advanceTimeBy(100_000)
        val before = links.size
        publisher.onNetworkChanged()
        runCurrent()
        assertEquals(before + 1, links.size)
        val next = assertIs<PublishState.Reconnecting>(publisher.state.value).nextAttemptAtMs
        assertEquals(currentTime + 1_000, next)
        onOpen = {}
        publisher.onNetworkChanged()
        runCurrent()
        assertIs<PublishState.Live>(publisher.state.value)
    }

    @Test
    fun 接続を試している途中で回線が変わったら_前の回線の時間切れを待たない() = test { publisher ->
        onOpen = { awaitCancellation() }
        publisher.start(target, noJitter)
        advanceTimeBy(1_000)
        publisher.onNetworkChanged()
        runCurrent()
        assertEquals(1, links.size)
        onOpen = {}
        advanceTimeBy(RtmpStreamPublisher.HURRY_MS + 1)
        assertEquals(2, links.size)
        assertIs<PublishState.Live>(publisher.state.value)
    }

    @Test
    fun 使っていた回線が無くなったら_書き込みの詰まりを待たずにつなぎ直す() = test { publisher ->
        publisher.start(target, noJitter)
        advanceTimeBy(15_000)
        publisher.onNetworkChanged()
        runCurrent()
        assertEquals(1, links.size, "まだ使える回線は切らない")
        links.last().gone = true
        publisher.onNetworkChanged()
        advanceTimeBy(1)
        assertEquals(2, links.size)
    }

    @Test
    fun 知らせの無い圏外は_書き込みが進まないことで見つける() = test { publisher ->
        publisher.start(target, noJitter)
        advanceTimeBy(20_000)
        links.last().stuckSince = currentTime
        publisher.onFrame(videoFrame(20_000, key = true))
        advanceTimeBy(RtmpStreamPublisher.BLOCKED_MS - 600)
        assertIs<PublishState.Live>(publisher.state.value)
        advanceTimeBy(1_200)
        assertIs<PublishState.Reconnecting>(publisher.state.value)
        assertTrue(links.last().aborted)
    }

    @Test
    fun 答えない相手は15秒で見切る() = test { publisher ->
        onOpen = { delay(Long.MAX_VALUE) }
        publisher.start(target, noJitter)
        advanceTimeBy(14_999)
        assertEquals(PublishState.Connecting, publisher.state.value)
        advanceTimeBy(2)
        assertIs<PublishState.Reconnecting>(publisher.state.value)
        assertTrue(links.last().aborted)
    }

    @Test
    fun つながってすぐ切れる相手には_間隔を延ばし続ける() = test { publisher ->
        onOpen = { it.lost.complete(PublishFailure.NETWORK) }
        publisher.start(target, noJitter)
        advanceTimeBy(100_000)
        assertTrue(links.size < 9, "${links.size}回つないだ")
    }

    @Test
    fun つなぐたびに形とキーフレームから始め_時刻は続きになる() = test { publisher ->
        var requests = 0
        backgroundScope.launch { publisher.keyFrameRequests.collect { requests++ } }
        publisher.start(target, noJitter)
        runCurrent()
        assertEquals(1, requests)
        publisher.onFrame(videoFrame(0, key = true))
        publisher.onFrame(audioFrame(10))
        publisher.onFrame(videoFrame(40))
        runCurrent()
        links.last().lost.complete(PublishFailure.NETWORK)
        runCurrent()
        publisher.onFrame(videoFrame(500, key = true))
        publisher.onFrame(audioFrame(510))
        advanceTimeBy(1_001)
        publisher.onFrame(videoFrame(1_010))
        publisher.onFrame(audioFrame(1_020))
        publisher.onFrame(videoFrame(1_050, key = true))
        publisher.onFrame(audioFrame(1_060))
        runCurrent()
        assertEquals(2, requests)
        assertEquals(listOf(0L, 10, 40), links[0].sent.map { it.second })
        assertEquals(listOf(1_050L, 1_060), links[1].sent.map { it.second })
        assertTrue(links[1].sent.first().first.isKeyFrame)
        assertEquals(1, links[1].formats.count { it != null })
        advanceTimeBy(1_000)
        assertEquals(2, publisher.stats.value.droppedVideoFrames)
        assertEquals(0, publisher.stats.value.droppedAudioFrames)
    }

    @Test
    fun キーフレームが来るまで毎秒頼む() = test { publisher ->
        var requests = 0
        backgroundScope.launch { publisher.keyFrameRequests.collect { requests++ } }
        publisher.start(target, noJitter)
        advanceTimeBy(3_500)
        assertEquals(4, requests)
        publisher.onFrame(videoFrame(0, key = true))
        advanceTimeBy(5_000)
        assertEquals(4, requests)
    }

    @Test
    fun 音すら追いつかない回線では_溜め続けずにつなぎ直す() = test { publisher ->
        publisher.start(target, noJitter)
        runCurrent()
        publisher.onFrame(videoFrame(0, key = true))
        runCurrent()
        links.last().stuckSince = Long.MAX_VALUE / 2
        for (ms in 0L..21_000 step 20) publisher.onFrame(audioFrame(ms))
        advanceTimeBy(600)
        assertIs<PublishState.Reconnecting>(publisher.state.value)
        assertEquals(0, publisher.stats.value.network.queuedMs)
    }

    @Test
    fun 終了は残りを送ってから告げ_つなぎ直しの途中なら待たずに終わる() = test { publisher ->
        publisher.start(target, noJitter)
        runCurrent()
        publisher.onFrame(videoFrame(0, key = true))
        publisher.onFrame(audioFrame(10))
        publisher.stop()
        assertEquals(PublishState.Idle, publisher.state.value)
        assertEquals(2, links.last().sent.size)
        assertTrue(links.last().finished)
        publisher.onFrame(videoFrame(40, key = true))
        publisher.stop()

        onOpen = refuse()
        publisher.start(target, noJitter)
        advanceTimeBy(60_000)
        val before = currentTime
        publisher.stop()
        assertEquals(before, currentTime)
        assertEquals(PublishState.Idle, publisher.state.value)
        val attempts = links.size
        advanceTimeBy(120_000)
        assertEquals(attempts, links.size)
    }

    @Test
    fun 送り切れなくても_終了は決めた長さで終わる() = test { publisher ->
        publisher.start(target, noJitter)
        runCurrent()
        links.last().stuckSince = currentTime
        publisher.onFrame(videoFrame(0, key = true))
        val before = currentTime
        publisher.stop()
        assertTrue(currentTime - before <= RtmpStreamPublisher.FLUSH_MS)
        assertFalse(links.last().finished)
        assertEquals(PublishState.Idle, publisher.state.value)
    }

    @Test
    fun 数は配信ごとに0から数え_二重の開始と閉じた後の開始は断る() = test { publisher ->
        publisher.start(target, noJitter)
        assertFailsWith<IllegalStateException> { publisher.start(target) }
        runCurrent()
        publisher.onFrame(videoFrame(0, key = true))
        links.last().lost.complete(PublishFailure.NETWORK)
        runCurrent()
        publisher.onFrame(videoFrame(40))
        advanceTimeBy(1_001)
        assertEquals(2, publisher.stats.value.droppedVideoFrames + links.first().sent.size)
        publisher.stop()
        publisher.start(target, noJitter)
        publisher.state.first { it is PublishState.Live }
        assertEquals(0, publisher.stats.value.droppedVideoFrames)
        publisher.close()
        assertFailsWith<IllegalStateException> { publisher.start(target) }
    }
}
