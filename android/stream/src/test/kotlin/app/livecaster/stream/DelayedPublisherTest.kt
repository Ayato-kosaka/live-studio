package app.livecaster.stream

import app.livecaster.core.Clock
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrame.Kind
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.core.youtube.Secret
import app.livecaster.stream.rtmp.PublishException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Test
import kotlin.random.Random
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 遅らせて送る（F-30）。送信は本物、接続と時計だけ仮のもの。 */
@OptIn(ExperimentalCoroutinesApi::class)
class DelayedPublisherTest {
    private class Sent(val frame: EncodedFrame, val atMs: Long, val timestampMs: Long)

    private inner class FakeLink(private val scope: TestScope) : PublishLink {
        val openedAt = scope.currentTime - origin
        val lost = CompletableDeferred<PublishFailure>()
        val sent = mutableListOf<Sent>()
        val sizes = mutableListOf<Int>()

        override suspend fun open(target: PublishTarget, codec: VideoCodec) = onOpen()

        override suspend fun sendFormats(video: VideoFormat?, audio: AudioFormat?, newVideo: VideoFormat?, newAudio: AudioFormat?, timestampMs: Long) {
            newVideo?.let { sizes += it.height }
        }

        override suspend fun sendFrame(frame: EncodedFrame, codec: VideoCodec, timestampMs: Long) {
            if (bytesPerMs != 0L) delay(frame.data.size / bytesPerMs)
            onSent(frame.data.size)
            sent += Sent(frame, scope.currentTime - origin, timestampMs)
        }

        override suspend fun readUntilClosed() {
            throw PublishException(lost.await(), "test")
        }

        override suspend fun finish() = Unit

        override fun blockedMs() = 0L

        override fun isGone() = false

        override fun abort() = Unit
    }

    private val links = mutableListOf<FakeLink>()
    private var onOpen: suspend () -> Unit = {}
    private var onSent: (Int) -> Unit = {}

    /** 回線の太さ。0 なら限りなし。 */
    private var bytesPerMs = 0L
    private val target = PublishTarget("rtmp://127.0.0.1/live2", Secret("k"))
    private var origin = 0L
    private val policy = ReconnectPolicy(jitter = 0.0)

    private fun test(delayMs: Long = 30_000, maxBytes: Long = 100_000_000, block: suspend TestScope.(DelayedPublisher) -> Unit) = runTest {
        val clock = object : Clock {
            override fun monotonicMs() = currentTime

            override fun epochMs() = currentTime
        }
        val dispatcher = StandardTestDispatcher(testScheduler)
        val inner = RtmpStreamPublisher(
            clock,
            dispatcher,
            { count ->
                onSent = count
                FakeLink(this).also(links::add)
            },
            Random(1),
            QueueLimits(),
        )
        val publisher = DelayedPublisher(inner, clock, delayMs, maxBytes, dispatcher)
        publisher.onVideoFormat(videoFormat())
        publisher.onAudioFormat(audioFormat())
        try {
            block(publisher)
        } finally {
            publisher.close()
        }
    }


    /** つながるのを確かめ終えたところを 0 とする。仮の接続は相手から閉じないので、閉じるのを待つ1秒がかかる。 */
    private fun TestScope.begin(publisher: DelayedPublisher) {
        publisher.start(target, policy)
        advanceTimeBy(1_000)
        runCurrent()
        origin = currentTime
    }

    /** 1秒に10コマ、2秒ごとにキーフレーム、音は1秒に20。元の時刻は [originMs] を 0 とする。 */
    private fun TestScope.feed(publisher: DelayedPublisher, ms: Long, originMs: Long = origin, videoBytes: () -> Int = { 100 }) {
        val end = currentTime + ms
        while (currentTime < end) {
            val at = currentTime - originMs
            if (at % 100 == 0L) publisher.onFrame(videoFrame(at, key = at % 2_000 == 0L, size = videoBytes()))
            publisher.onFrame(audioFrame(at))
            advanceTimeBy(50)
            runCurrent()
        }
    }

    private fun FakeLink.video() = sent.filter { it.frame.kind == Kind.VIDEO }

    @Test
    fun 撮った速さのまま_決めた長さだけ遅れて欠けずに届く() = test { publisher ->
        begin(publisher)
        assertIs<PublishState.Live>(publisher.state.value)
        assertEquals(1, links.size, "先に、つながるかを確かめる")
        feed(publisher, 60_000)
        assertEquals(2, links.size)
        assertTrue(links[0].sent.isEmpty())
        val sent = links[1].sent
        assertEquals(25_000, links[1].openedAt, "時刻が来る少し前につなぐ")
        assertTrue(sent.all { it.atMs - it.timestampMs in 30_000..30_050 }, "${sent.map { it.atMs - it.timestampMs }.toSet()}")
        assertEquals((0L..30_000 step 100).toList(), links[1].video().map { it.timestampMs })
        assertEquals((0L..30_000 step 50).toList(), sent.filter { it.frame.kind == Kind.AUDIO }.map { it.timestampMs })
        assertNull(publisher.progress.value.firstSendAtMs)
        assertTrue(publisher.progress.value.remainingMs in 28_500..31_000)
        assertTrue(publisher.stats.value.network.queuedMs < 300)
    }

    @Test
    fun 始めるまでの残りが分かる() = test { publisher ->
        begin(publisher)
        feed(publisher, 10_000)
        assertEquals(origin + 30_000, publisher.progress.value.firstSendAtMs)
        assertFalse(publisher.stats.value.network.connected, "送っていないあいだを、回線の実績に数えない")
        assertIs<PublishState.Live>(publisher.state.value)
    }

    @Test
    fun 鍵の間違いは_遅らせる前に分かる() = test { publisher ->
        onOpen = { throw PublishException(PublishFailure.REJECTED, "test") }
        publisher.start(target, policy)
        runCurrent()
        assertEquals(PublishState.Failed(PublishFailure.REJECTED), publisher.state.value)
        publisher.stop()
        assertEquals(PublishState.Idle, publisher.state.value)
    }

    @Test
    fun 切れて戻っても_溜めた分の続きから送り_遅れを取り戻す() = test { publisher ->
        begin(publisher)
        feed(publisher, 40_000)
        onOpen = { throw PublishException(PublishFailure.NETWORK, "test") }
        links.last().lost.complete(PublishFailure.NETWORK)
        val before = links[1].video().last().timestampMs
        feed(publisher, 10_000)
        assertIs<PublishState.Reconnecting>(publisher.state.value)
        onOpen = {}
        feed(publisher, 8_000)
        val after = links.last().video()
        assertEquals(1, assertIs<PublishState.Live>(publisher.state.value).reconnects)
        assertTrue(after.first().frame.isKeyFrame)
        assertTrue(after.first().timestampMs - before in 1..2_000, "失うのは、次のキーフレームまでだけ: $before → ${after.first().timestampMs}")
        feed(publisher, 72_000)
        val times = links.last().video().map { it.timestampMs }
        assertEquals((times.first()..times.last() step 100).toList(), times, "続きに欠けが無い")
        assertTrue(links.last().sent.last().let { it.atMs - it.timestampMs } in 30_000..30_100, "決めた遅れに戻る")
        assertTrue(publisher.stats.value.droppedVideoFrames < 20)
    }

    @Test
    fun 長く切れていても_メモリの上限を超えず_古いほうから捨てる() = test(maxBytes = 2_000_000) { publisher ->
        begin(publisher)
        // 1秒に約20KB。上限は100秒分。
        feed(publisher, 35_000) { 2_000 }
        onOpen = { throw PublishException(PublishFailure.NETWORK, "test") }
        links.last().lost.complete(PublishFailure.NETWORK)
        val lastSent = links.last().video().last().timestampMs
        feed(publisher, 300_000) { 2_000 }
        onOpen = {}
        feed(publisher, 40_000) { 2_000 }
        val after = links.last().video()
        assertTrue(after.first().frame.isKeyFrame)
        assertTrue(after.first().timestampMs > lastSent + 150_000)
        val times = after.map { it.timestampMs }
        assertEquals((times.first()..times.last() step 100).toList(), times)
        assertTrue(publisher.stats.value.droppedVideoFrames > 1_500)
    }

    @Test
    fun 映像を作り直して時刻が0に戻っても_送信は続きになる() = test { publisher ->
        begin(publisher)
        feed(publisher, 35_000)
        advanceTimeBy(3_000)
        publisher.onVideoFormat(videoFormat(1280, 720))
        feed(publisher, 40_000, originMs = currentTime)
        assertEquals(2, links.size, "つなぎ直さない")
        val video = links[1].video()
        assertTrue(video.map { it.timestampMs }.zipWithNext().all { (a, b) -> b > a })
        assertTrue(video.all { it.atMs - it.timestampMs in 30_000..30_100 })
        assertEquals(listOf(1080, 720), links[1].sizes, "形は、それを使う絵の前に変わる")
        assertEquals(38_000, video.first { it.timestampMs > 35_000 }.timestampMs)
    }

    @Test
    fun 送り切ってから終えられる() = test { publisher ->
        begin(publisher)
        feed(publisher, 60_000)
        val draining = async { publisher.drain() }
        advanceTimeBy(20_000)
        assertFalse(draining.isCompleted)
        assertTrue(publisher.progress.value.remainingMs in 8_000..11_500)
        // 終えると決めた後のものは足さない。
        publisher.onFrame(videoFrame(80_000, key = true))
        advanceTimeBy(10_500)
        assertTrue(draining.isCompleted)
        publisher.stop()
        assertEquals(59_900, links[1].video().last().timestampMs)
        assertEquals(PublishState.Idle, publisher.state.value)
    }

    @Test
    fun 送り始める前に終えても_撮った分は届けられる() = test { publisher ->
        begin(publisher)
        feed(publisher, 5_000)
        val draining = async { publisher.drain() }
        advanceTimeBy(31_000)
        assertTrue(draining.isCompleted)
        publisher.stop()
        assertEquals(4_900, links.last().video().last().timestampMs)
    }

    @Test
    fun つながらないまま終えるときは_いつまでも待たない() = test { publisher ->
        begin(publisher)
        feed(publisher, 40_000)
        onOpen = { throw PublishException(PublishFailure.NETWORK, "test") }
        links.last().lost.complete(PublishFailure.NETWORK)
        val draining = async { publisher.drain() }
        advanceTimeBy(30_000)
        assertFalse(draining.isCompleted)
        advanceTimeBy(DelayedPublisher.DRAIN_GRACE_MS + 1_000)
        assertTrue(draining.isCompleted)
    }

    @Test
    fun すぐ終えるときは_残りを捨てる() = test { publisher ->
        begin(publisher)
        feed(publisher, 40_000)
        publisher.stop()
        val count = links.last().sent.size
        advanceTimeBy(40_000)
        assertEquals(count, links.last().sent.size)
        assertEquals(0, publisher.progress.value.remainingMs)
        // もう一度始めると、前の残りは混ざらない。
        begin(publisher)
        feed(publisher, 40_000)
        assertEquals(0, links.last().video().first().timestampMs)
    }

    @Test
    fun 送信があきらめた後に始め直しても_溜めた分の続きから送る() = test { publisher ->
        begin(publisher)
        feed(publisher, 24_000)
        onOpen = { throw PublishException(PublishFailure.REJECTED, "test") }
        feed(publisher, 3_000)
        assertEquals(PublishState.Failed(PublishFailure.REJECTED), publisher.state.value)
        onOpen = {}
        publisher.start(target, policy)
        feed(publisher, 10_000)
        assertEquals(0, assertNotNull(links.last().video().firstOrNull()).timestampMs)
        assertIs<PublishState.Live>(publisher.state.value)
    }

    @Test
    fun 細い回線では_下げた効果が_遅らせる長さを待たずに分かる() = test { publisher ->
        var size = 10_000
        begin(publisher)
        feed(publisher, 34_000) { size }
        // 1秒に100KB 撮っているところへ、60KB しか通らなくする。
        bytesPerMs = 60
        feed(publisher, 10_000) { size }
        val narrow = publisher.stats.value.network.queuedMs
        assertTrue(narrow > 10_000, "このままだとどれだけ遅れるか: $narrow")
        size = 2_000
        feed(publisher, 5_000) { size }
        val lowered = publisher.stats.value.network.queuedMs
        assertTrue(lowered < narrow - 2_000, "$narrow → $lowered")
        assertEquals(0, publisher.stats.value.droppedVideoFrames, "上限までは、遅れても捨てない")
    }

    @Test
    fun 上限から_使えるビットレートが決まる() {
        assertEquals(8_000, DelayedPublisher.maxKbps(60_000, 75_000_000))
        assertTrue(DelayedPublisher.maxKbps(30_000, 75_000_000) > 12_000)
    }
}
