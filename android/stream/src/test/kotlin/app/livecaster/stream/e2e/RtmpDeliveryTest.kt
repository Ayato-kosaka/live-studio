package app.livecaster.stream.e2e

import app.livecaster.core.Clock
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrame.Kind
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.youtube.Secret
import app.livecaster.stream.DelayedPublisher
import app.livecaster.stream.PublishFailure
import app.livecaster.stream.PublishState
import app.livecaster.stream.PublishTarget
import app.livecaster.stream.QueueLimits
import app.livecaster.stream.ReconnectPolicy
import app.livecaster.stream.RtmpStreamPublisher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.AfterClass
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Test
import java.io.File
import java.net.ServerSocket
import javax.net.ssl.SSLSocketFactory
import kotlin.random.Random
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

/** 本物の RTMP 受信サーバー（ffmpeg）に送り、届いたものを ffprobe で送る前と突き合わせる。 */
class RtmpDeliveryTest {
    private val clock = object : Clock {
        override fun monotonicMs() = System.nanoTime() / 1_000_000

        override fun epochMs() = System.currentTimeMillis()
    }
    private val policy = ReconnectPolicy(initialDelayMs = 300, jitter = 0.0)
    private val open = mutableListOf<AutoCloseable>()

    @Before
    fun setUp() = Ffmpeg.requireInstalled()

    @After
    fun tearDown() = open.asReversed().forEach(AutoCloseable::close)

    private fun <T : AutoCloseable> T.owned(): T = also { open += it }

    private fun freePort() = ServerSocket(0).use { it.localPort }

    private fun receiver(port: Int, name: String) = Receiver(port, File(directory, "$name.flv")).owned()

    private fun publisher(tls: SSLSocketFactory? = null) = when (tls) {
        null -> RtmpStreamPublisher(clock)
        else -> RtmpStreamPublisher(
            clock,
            Dispatchers.IO,
            RtmpStreamPublisher.rtmpLinks(clock, tls),
            Random.Default,
            QueueLimits(),
        )
    }.owned()

    private fun target(port: Int, scheme: String = "rtmp") =
        PublishTarget("$scheme://localhost:$port/live2", Secret(KEY))

    private fun RtmpStreamPublisher.formats(clip: Clip) {
        onVideoFormat(clip.video)
        onAudioFormat(clip.audio)
    }

    /** 時刻のとおりの速さ（[speed] 倍）で渡す。 */
    private fun RtmpStreamPublisher.feed(frames: List<EncodedFrame>, speed: Double = 1.0, onEach: (Long) -> Unit = {}) {
        val startNs = System.nanoTime()
        val firstUs = frames.first().ptsUs
        for (frame in frames) {
            val aheadNs = ((frame.ptsUs - firstUs) * 1_000 / speed).toLong() - (System.nanoTime() - startNs)
            if (aheadNs > 0) Thread.sleep(aheadNs / 1_000_000, (aheadNs % 1_000_000).toInt())
            onFrame(frame)
            onEach((frame.ptsUs - firstUs) / 1_000)
        }
    }

    private suspend inline fun <reified T : PublishState> RtmpStreamPublisher.await(): T =
        withTimeout(20_000) { state.first { it is T } as T }

    private fun assertSame(sent: Probe, received: Probe, shiftMs: Long = 0) {
        assertEquals(sent.streams.toSet(), received.streams.toSet())
        for (kind in Kind.entries) {
            val expected = sent.fromFirstVideo().of(kind).map { it.copy(ptsMs = it.ptsMs + shiftMs, dtsMs = it.dtsMs + shiftMs) }
            // 中身の指紋・時刻・順番がすべて同じなら、欠落も音ずれも無い。
            assertEquals(expected, received.of(kind), "$kind")
        }
    }

    private fun assertMonotonic(probe: Probe) {
        for (kind in Kind.entries) {
            val times = probe.of(kind).map { it.dtsMs }
            assertTrue(times.zipWithNext().all { (a, b) -> b > a }, "$kind の時刻が進んでいない")
        }
    }

    @Test
    fun H264とAACが_欠けも時刻のずれも無く届く() = runBlocking {
        val port = freePort()
        val receiver = receiver(port, "plain")
        val publisher = publisher()
        publisher.formats(h264)
        publisher.start(target(port), policy)
        publisher.await<PublishState.Live>()
        publisher.feed(h264.frames, speed = 2.0)
        publisher.stop()

        val received = receiver.awaitEnd()
        assertContains(received.streams, "h264|640|360")
        assertContains(received.streams, "aac|48000|2")
        assertSame(Ffmpeg.probe(h264.file), received)
        assertContains(Ffmpeg.videoConfiguration(receiver.file), "MD5:")
        assertEquals(Ffmpeg.videoConfiguration(h264.file), Ffmpeg.videoConfiguration(receiver.file))
        assertMonotonic(received)
        assertEquals("", Ffmpeg.decodeErrors(receiver.file))
        assertEquals(PublishState.Idle, publisher.state.value)
        assertEquals(0, publisher.stats.value.droppedVideoFrames)
        assertTrue(publisher.stats.value.bytesSent > h264.frames.sumOf { it.data.size })
    }

    @Test
    fun HEVCも_拡張した形で欠けなく届く() = runBlocking {
        val clip = Clip.make(directory, VideoCodec.HEVC, "640x360", seconds = 4, kbps = 1_000)
        val port = freePort()
        val receiver = receiver(port, "hevc")
        val publisher = publisher()
        publisher.formats(clip)
        publisher.start(target(port), policy)
        publisher.await<PublishState.Live>()
        publisher.feed(clip.frames, speed = 2.0)
        publisher.stop()

        val received = receiver.awaitEnd()
        assertContains(received.streams, "hevc|640|360")
        assertSame(Ffmpeg.probe(clip.file), received)
        assertEquals("", Ffmpeg.decodeErrors(receiver.file))
    }

    @Test
    fun 四時間三十九分の境目をまたいでも_時刻が狂わない() = runBlocking {
        // RTMP の時刻の欄は24ビットで、16,777,215ミリ秒で足りなくなる。
        val shiftMs = 16_777_215L - 3_000
        val port = freePort()
        val receiver = receiver(port, "extended")
        val publisher = publisher()
        publisher.formats(h264)
        publisher.start(target(port), policy)
        publisher.await<PublishState.Live>()
        publisher.feed(h264.shifted(shiftMs), speed = 2.0)
        publisher.stop()
        val received = receiver.awaitEnd()
        assertSame(Ffmpeg.probe(h264.file), received, shiftMs)

        // 境目の後につなぎ直すと、最初の時刻から拡張の欄を使う。
        val later = receiver(port, "extended-start")
        publisher.start(target(port), policy)
        publisher.await<PublishState.Live>()
        publisher.feed(h264.shifted(86_400_000), speed = 2.0)
        publisher.stop()
        assertSame(Ffmpeg.probe(h264.file), later.awaitEnd(), 86_400_000)
    }

    @Test
    fun 途中で解像度が変わっても_受けた側が復号できる() = runBlocking {
        val small = Clip.make(directory, VideoCodec.H264, "320x180", seconds = 3, kbps = 500)
        val port = freePort()
        val receiver = receiver(port, "resize")
        val publisher = publisher()
        publisher.formats(h264)
        publisher.start(target(port), policy)
        publisher.await<PublishState.Live>()
        publisher.feed(h264.frames, speed = 2.0)
        publisher.onVideoFormat(small.video)
        publisher.feed(small.shifted(h264.durationMs), speed = 2.0)
        publisher.stop()
        receiver.awaitEnd()

        val sizes = Ffmpeg.run(
            "ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "frame=width,height",
            "-of", "csv=p=0", receiver.file.path,
        ).lines().map { it.trim(',') }.filter(String::isNotBlank)
        assertEquals(
            List(h264.count(Kind.VIDEO)) { "640,360" } + List(small.count(Kind.VIDEO)) { "320,180" },
            sizes,
        )
        assertEquals("", Ffmpeg.decodeErrors(receiver.file))
    }

    @Test
    fun 受信側が落ちたら_同じ鍵でつなぎ直し_キーフレームから時刻の続きを送る() = runBlocking {
        val port = freePort()
        val first = receiver(port, "before")
        val publisher = publisher()
        publisher.formats(h264)
        publisher.start(target(port), policy)
        publisher.await<PublishState.Live>()
        lateinit var second: Receiver
        val frames = h264.frames + h264.shifted(h264.durationMs)
        var step = 0
        publisher.feed(frames) { ms ->
            if (step == 0 && ms > 4_000) {
                step = 1
                first.kill()
            }
            if (step == 1 && ms > 6_500) {
                step = 2
                assertIs<PublishState.Reconnecting>(publisher.state.value)
                second = receiver(port, "after")
            }
        }
        val live = assertIs<PublishState.Live>(publisher.state.value)
        assertEquals(1, live.reconnects)
        publisher.stop()

        val after = second.awaitEnd()
        val before = Ffmpeg.probe(first.file)
        assertTrue(before.of(Kind.VIDEO).size > 100)
        assertTrue(after.packets.minOf { it.dtsMs } > before.packets.maxOf { it.dtsMs })
        assertTrue(after.of(Kind.VIDEO).first().isKey)
        assertMonotonic(after)
        // 時刻がどちらも元のままなので、映像と音のずれは切れる前と変わらない。
        val sent = sentPackets(frames)
        for (kind in Kind.entries) {
            val received = after.of(kind).map { it.ptsMs }
            assertEquals(sent.getValue(kind).filter { it >= received.first() }, received, "$kind")
        }
        assertEquals("", Ffmpeg.decodeErrors(second.file))
        assertTrue(publisher.stats.value.droppedVideoFrames > 0)
        assertEquals(0, publisher.stats.value.droppedAudioFrames)
    }

    private fun sentPackets(frames: List<EncodedFrame>) = frames.groupBy({ it.kind }, { it.ptsUs / 1_000 })

    @Test
    fun 回線が細くなったら_映像だけをキーフレームの手前まで捨て_音は全部届ける() = runBlocking {
        val port = freePort()
        val receiver = receiver(port, "narrow")
        val relay = Relay(port).owned()
        val publisher = publisher()
        publisher.formats(h264)
        publisher.start(target(relay.port), policy)
        publisher.await<PublishState.Live>()
        val frames = (0L until 4).flatMap { h264.shifted(it * h264.durationMs) }
        var longestMs = 0L
        publisher.feed(frames) { ms ->
            // 素材は 2Mbps。10秒のあいだ 0.6Mbps しか通らなくする。
            relay.bytesPerSecond = if (ms in 3_000..13_000) 75_000 else Long.MAX_VALUE
            longestMs = maxOf(longestMs, publisher.stats.value.network.queuedMs)
        }
        assertEquals(0, assertIs<PublishState.Live>(publisher.state.value).reconnects, "細いだけでは切らない")
        val stats = publisher.stats.value
        publisher.stop()
        val received = receiver.awaitEnd()

        val video = frames.filter { it.kind == Kind.VIDEO }
        val got = received.of(Kind.VIDEO).map { it.ptsMs }.toSet()
        val missing = video.count { it.ptsUs / 1_000 !in got }
        assertTrue(missing > 30, "細くした分だけ捨てているはず")
        assertEquals(missing.toLong(), stats.droppedVideoFrames, "数えた数と、届かなかった数が同じ")
        for ((previous, frame) in video.zipWithNext()) {
            val resumed = previous.ptsUs / 1_000 !in got && frame.ptsUs / 1_000 in got
            assertTrue(!resumed || frame.isKeyFrame, "${frame.ptsUs} で参照の切れた絵を送った")
        }
        assertEquals("", Ffmpeg.decodeErrors(receiver.file))
        assertEquals(sentPackets(frames).getValue(Kind.AUDIO), received.of(Kind.AUDIO).map { it.ptsMs })
        assertEquals(0, stats.droppedAudioFrames)
        assertMonotonic(received)
        assertTrue(longestMs in 2_000..7_000, "送信待ちの最長 $longestMs")
    }

    @Test
    fun 遅らせて送っても_中身は同じで_切れたら溜めた分の続きから送る() = runBlocking {
        val port = freePort()
        val check = receiver(port, "delay-check")
        val publisher = DelayedPublisher(publisher(), clock, delayMs = 8_000, maxBytes = 50_000_000).owned()
        publisher.onVideoFormat(h264.video)
        publisher.onAudioFormat(h264.audio)
        publisher.start(target(port), policy)
        withTimeout(20_000) { publisher.state.first { it is PublishState.Live } }
        check.kill()
        val first = receiver(port, "delay-before")
        val frames = (0L until 3).flatMap { h264.shifted(it * h264.durationMs) }
        lateinit var second: Receiver
        var step = 0
        val startNs = System.nanoTime()
        for (frame in frames) {
            val aheadMs = frame.ptsUs / 1_000 - (System.nanoTime() - startNs) / 1_000_000
            if (aheadMs > 0) Thread.sleep(aheadMs)
            publisher.onFrame(frame)
            if (step == 0 && frame.ptsUs > 12_000_000) {
                step = 1
                first.kill()
            }
            // つなぎ直しは 0.3・0.9・2.1・4.5 秒後。待ち受けを確かめる前につながれないように、あいだに立てる。
            if (step == 1 && frame.ptsUs > 14_800_000) {
                step = 2
                second = receiver(port, "delay-after")
            }
        }
        publisher.drain()
        publisher.stop()

        val before = Ffmpeg.probe(first.file)
        val after = second.awaitEnd()
        // 遅らせるときの時刻は、最初の絵が 0。
        val originUs = frames.first { it.kind == Kind.VIDEO }.ptsUs
        val sent = frames.filter { it.ptsUs >= originUs }.groupBy({ it.kind }, { (it.ptsUs - originUs) / 1_000 })
        for (kind in Kind.entries) {
            assertEquals(sent.getValue(kind).take(before.of(kind).size), before.of(kind).map { it.ptsMs }, "$kind は、最初の絵から")
            val received = after.of(kind).map { it.ptsMs }
            assertEquals(sent.getValue(kind).filter { it >= received.first() }, received, "$kind は、最後まで欠けない")
        }
        assertTrue(after.of(Kind.VIDEO).first().isKey)
        // 受信側は落ちたときに書き出していない分があるので、時刻でおおよそを見る。撮っていた時刻（12秒）より、遅らせた分だけ前から続く。
        assertTrue(after.of(Kind.VIDEO).first().ptsMs in 3_000..7_000, "${after.of(Kind.VIDEO).first().ptsMs}")
        assertEquals("", Ffmpeg.decodeErrors(second.file))
    }

    @Test
    fun 黙って止まった回線は_回線が変わった知らせの後すぐ見切る() = runBlocking {
        val port = freePort()
        val dead = receiver(port, "silent")
        val relay = Relay(port).owned()
        val publisher = publisher()
        publisher.formats(h264)
        publisher.start(target(relay.port), policy)
        publisher.await<PublishState.Live>()
        val frames = (0L until 4).flatMap { h264.shifted(it * h264.durationMs) }
        var lostAtMs = 0L
        lateinit var second: Receiver
        publisher.feed(frames) { ms ->
            if (ms > 2_000 && relay.bytesPerSecond != 0L && lostAtMs == 0L) {
                relay.bytesPerSecond = 0
                publisher.onNetworkChanged()
            }
            if (lostAtMs == 0L && publisher.state.value is PublishState.Reconnecting) {
                lostAtMs = ms
                dead.kill()
                second = receiver(port, "silent-after")
                relay.bytesPerSecond = Long.MAX_VALUE
            }
        }
        // 端末の中の箱（256KB）が埋まるまでと、進まないのを見る3秒。
        assertTrue(lostAtMs in 3_000..9_000, "$lostAtMs で見切った")
        assertIs<PublishState.Live>(publisher.state.value)
        publisher.stop()
        assertTrue(second.awaitEnd().of(Kind.VIDEO).first().isKey)
    }

    @Test
    fun 証明書が正しいサーバーには_暗号化して欠けなく届く() = runBlocking {
        val certificate = TestCertificate(directory, "localhost")
        val port = freePort()
        val receiver = receiver(port, "tls")
        val relay = Relay(port, certificate.server).owned()
        val publisher = publisher(certificate.client.socketFactory)
        publisher.formats(h264)
        publisher.start(target(relay.port, "rtmps"), policy)
        publisher.await<PublishState.Live>()
        publisher.feed(h264.frames, speed = 2.0)
        publisher.stop()
        assertSame(Ffmpeg.probe(h264.file), receiver.awaitEnd())
    }

    @Test
    fun 信頼できない証明書と_名前の違う証明書には送らない() = runBlocking {
        val localhost = TestCertificate(directory, "localhost")
        val other = TestCertificate(directory, "other.example")
        val cases = listOf(
            "OS が信頼していない" to (localhost.server to publisher()),
            "名前が違う" to (other.server to publisher(other.client.socketFactory)),
        )
        for ((name, case) in cases) {
            val (server, publisher) = case
            ServerSocket(0).use { upstream ->
                upstream.soTimeout = 1
                val relay = Relay(upstream.localPort, server).owned()
                publisher.start(target(relay.port, "rtmps"), policy)
                assertEquals(PublishFailure.TLS, publisher.await<PublishState.Reconnecting>().cause, name)
                waitUntil("$name: つなぎ直しを続けていない") { relay.accepted >= 2 }
                publisher.stop()
                assertNotEquals(true, runCatching { upstream.accept() }.isSuccess, "$name: 中身を送ってしまった")
            }
        }
    }

    private fun Clip.count(kind: Kind) = frames.count { it.kind == kind }

    companion object {
        private const val KEY = "e2e0-secret-key-9999"
        private lateinit var directory: File
        private lateinit var h264: Clip

        @BeforeClass
        @JvmStatic
        fun makeClip() {
            Ffmpeg.requireInstalled()
            directory = kotlin.io.path.createTempDirectory("rtmp").toFile()
            h264 = Clip.make(directory, VideoCodec.H264, "640x360", seconds = 6, kbps = 2_000)
        }

        @AfterClass
        @JvmStatic
        fun clean() {
            if (::directory.isInitialized) directory.deleteRecursively()
        }
    }
}
