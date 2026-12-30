package app.livecaster.stream.receive

import app.livecaster.core.Clock
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrame.Kind
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.stream.e2e.Clip
import app.livecaster.stream.e2e.Ffmpeg
import app.livecaster.stream.e2e.waitUntil
import app.livecaster.stream.rtmp.Nal
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import kotlin.random.Random
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

/** 本物の送り手（ffmpeg）から受ける。 */
class RtmpReceiverTest {
    @get:Rule
    val folder = TemporaryFolder()

    private class Heard : RtmpReceiver.Listener {
        val events = CopyOnWriteArrayList<String>()
        val video = CopyOnWriteArrayList<VideoFormat>()
        val audio = CopyOnWriteArrayList<AudioFormat>()
        val frames = CopyOnWriteArrayList<EncodedFrame>()

        override fun onConnected() {
            events += "connected"
        }

        override fun onDisconnected(problem: ReceiveProblem?) {
            events += "disconnected $problem"
        }

        override fun onVideoFormat(format: VideoFormat) {
            video += format
        }

        override fun onAudioFormat(format: AudioFormat) {
            audio += format
        }

        override fun onFrame(frame: EncodedFrame) {
            frames += frame
        }

        fun of(kind: Kind) = frames.filter { it.kind == kind }
    }

    private object SystemClock : Clock {
        override fun monotonicMs() = System.nanoTime() / 1_000_000

        override fun epochMs() = System.currentTimeMillis()
    }

    private val heard = Heard()
    private var receiver: RtmpReceiver? = null
    private val senders = mutableListOf<Process>()

    private fun receive(reaches: (InetAddress) -> Boolean = { true }): RtmpReceiver =
        RtmpReceiver("ab12cd34", reaches, SystemClock, heard, ports = listOf(0)).also { receiver = it }

    private fun send(file: File, key: String = "ab12cd34", vararg codec: String = arrayOf("-c", "copy")): Process = ProcessBuilder(
        "ffmpeg", "-v", "error", "-re", "-i", file.path, *codec, "-f", "flv", "rtmp://127.0.0.1:${receiver!!.port}/live/$key",
    ).redirectErrorStream(true).redirectOutput(File(folder.root, "sender-${senders.size}.log")).start().also { senders += it }

    @Before
    fun 道具がある() = Ffmpeg.requireInstalled()

    @After
    fun 片づける() {
        receiver?.close()
        senders.forEach { it.destroyForcibly().waitFor() }
    }

    @Test
    fun 送った映像と音が_1バイトも変わらずに届く() {
        val clip = Clip.make(folder.root, VideoCodec.H264, "1280x720", seconds = 3, kbps = 3_000)
        receive()
        assertTrue(send(clip.file).waitFor(20, TimeUnit.SECONDS))
        waitUntil("終わりが届かない") { heard.events.size == 2 }

        assertEquals(listOf("connected", "disconnected null"), heard.events)
        assertEquals("H264 1280x720", heard.video.single().toString().substringBefore('@'))
        assertContentEquals(clip.video.sps, heard.video.single().sps)
        assertContentEquals(clip.video.pps, heard.video.single().pps)
        assertContentEquals(clip.audio.asc, heard.audio.single().asc)
        // 比べる素材は最初の映像から始まる。それより前の音も、受ける側には届いている。
        val received = heard.frames.dropWhile { it.kind == Kind.AUDIO }
        for (kind in Kind.entries) {
            val sent = clip.frames.filter { it.kind == kind }
            val got = received.filter { it.kind == kind }
            assertEquals(sent.size, got.size, "$kind の数")
            for ((a, b) in sent.zip(got)) {
                // 素材の側は、区切りの印や形も入ったまま。受けた側は決まりどおり外してある。
                assertContentEquals(pictures(a), pictures(b))
                assertEquals(a.isKeyFrame, b.isKeyFrame)
                assertEquals(a.ptsUs - sent[0].ptsUs, b.ptsUs - got[0].ptsUs)
            }
        }
        // 映像と音の時刻のずれも、送った側と同じ。
        fun gap(frames: List<EncodedFrame>) = frames.first { it.kind == Kind.AUDIO }.ptsUs - frames.first { it.kind == Kind.VIDEO }.ptsUs
        assertEquals(gap(clip.frames), gap(received))
        assertEquals("", decode(heard.video.single(), heard.of(Kind.VIDEO)))
    }

    /** 受けたものを、ファイルにして本物の復号器に通す。参照の切れた絵があれば苦情が出る。 */
    private fun decode(format: VideoFormat, frames: List<EncodedFrame>): String {
        val start = byteArrayOf(0, 0, 0, 1)
        val file = File(folder.root, "received.h264")
        file.outputStream().use { out ->
            listOf(start, format.sps, start, format.pps).forEach(out::write)
            frames.forEach { out.write(it.data) }
        }
        return Ffmpeg.decodeErrors(file)
    }

    private fun pictures(frame: EncodedFrame): ByteArray {
        if (frame.kind == Kind.AUDIO) return frame.data
        val kept = ByteArrayOutputStream()
        Nal.forEachPicture(frame.data, VideoCodec.H264) { from, to -> kept.write(frame.data, from, to - from) }
        return kept.toByteArray()
    }

    @Test
    fun 順番を入れ替えて符号化した映像も_表示の時刻で届く() {
        val file = File(folder.root, "b.flv")
        Ffmpeg.run(
            "ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30", "-t", "2",
            "-c:v", "libx264", "-bf", "2", "-g", "30", "-pix_fmt", "yuv420p", file.path,
        )
        receive()
        assertTrue(send(file).waitFor(20, TimeUnit.SECONDS))
        waitUntil("終わりが届かない") { heard.events.size == 2 }
        val times = heard.of(Kind.VIDEO).map { it.ptsUs / 1_000 }
        assertEquals(60, times.size)
        assertNotEquals(times.sorted(), times)
        assertEquals(60, times.toSet().size)
        assertTrue(times.sorted().zipWithNext().all { (a, b) -> b - a in 32..35 }, times.toString())
    }

    @Test
    fun 合言葉の違う機器はつながらず_何度も間違えると話を聞かない() {
        val clip = Clip.make(folder.root, VideoCodec.H264, "320x240", seconds = 1, kbps = 300)
        val receiver = receive()
        repeat(RtmpReceiver.MAX_WRONG_KEYS) {
            val sender = send(clip.file, key = "wrong$it")
            assertTrue(sender.waitFor(10, TimeUnit.SECONDS))
            assertNotEquals(0, sender.exitValue())
        }
        // 正しい合言葉でも、しばらくは手順にも入れない。
        Socket("127.0.0.1", receiver.port).use { socket ->
            socket.soTimeout = 2_000
            socket.getOutputStream().write(ByteArray(1537) { if (it == 0) 3 else 0 })
            assertEquals(-1, try { socket.getInputStream().read() } catch (_: IOException) { -1 })
        }
        assertEquals(emptyList(), heard.events.toList())
        assertTrue(heard.frames.isEmpty())
    }

    @Test
    fun 別の回線の機器とは話さない() {
        receive(reaches = { false })
        Socket("127.0.0.1", receiver!!.port).use { socket ->
            socket.soTimeout = 2_000
            assertEquals(-1, try { socket.getInputStream().read() } catch (_: IOException) { -1 })
        }
    }

    @Test
    fun 切れても_つなぎ直せばまた届く() {
        val clip = Clip.make(folder.root, VideoCodec.H264, "320x240", seconds = 5, kbps = 300)
        receive()
        val first = send(clip.file)
        waitUntil("届かない") { heard.of(Kind.VIDEO).size > 10 }
        first.destroyForcibly().waitFor()
        waitUntil("切れたと分からない") { heard.events.size == 2 }
        val before = heard.frames.size
        send(clip.file)
        waitUntil("戻らない") { heard.frames.size > before + 10 }
        assertEquals(listOf("connected", "disconnected null", "connected"), heard.events)
        assertTrue(heard.frames[before].kind == Kind.AUDIO || heard.frames[before].isKeyFrame)
    }

    @Test
    fun 古い接続が残っていても_新しくつないだ方に入れ替える() {
        val clip = Clip.make(folder.root, VideoCodec.H264, "320x240", seconds = 5, kbps = 300)
        receive()
        send(clip.file)
        waitUntil("届かない") { heard.of(Kind.VIDEO).size > 10 }
        send(clip.file)
        waitUntil("入れ替わらない") { heard.events.size == 3 }
        assertEquals(listOf("connected", "disconnected null", "connected"), heard.events)
        waitUntil("新しい方の形が届かない") { heard.video.size == 2 }
    }

    @Test
    fun 受け取れない映像は_理由を付けて断る() {
        val large = Clip.make(folder.root, VideoCodec.H264, "2560x1440", seconds = 1, kbps = 3_000)
        receive()
        send(large.file)
        waitUntil("断らない") { heard.events.size == 2 }
        send(large.file, codec = arrayOf("-an", "-vf", "scale=320:240", "-c:v", "flv1"))
        waitUntil("断らない") { heard.events.size == 4 }
        assertEquals(
            listOf("connected", "disconnected TOO_LARGE", "connected", "disconnected CODEC"),
            heard.events.toList(),
        )
        assertTrue(heard.frames.none { it.kind == Kind.VIDEO })
    }

    @Test
    fun でたらめなものが届いても_待ち受けは続く() {
        val clip = Clip.make(folder.root, VideoCodec.H264, "320x240", seconds = 1, kbps = 300)
        val receiver = receive()
        val random = Random(7)
        repeat(20) {
            Socket("127.0.0.1", receiver.port).use { socket ->
                socket.soTimeout = 200
                try {
                    socket.getOutputStream().write(ByteArray(1537 * 2) { i -> if (i == 0) 3 else 0 } + random.nextBytes(5_000))
                    val answered = socket.getInputStream().readBytes().size
                    assertTrue(answered < 10_000, "$answered")
                } catch (_: IOException) {
                    // 断られてよい。
                }
            }
        }
        assertTrue(send(clip.file).waitFor(20, TimeUnit.SECONDS))
        waitUntil("受けられない") { heard.events.size == 2 }
        assertTrue(heard.frames.isNotEmpty())
    }

    /** 返事を読まずに、返事の要る知らせだけを送り続ける。こちらの書き込みが止まっても、決まった長さで切る。 */
    @Test
    fun 返事を読まずに居座る相手も_切る() {
        val receiver = receive()
        val started = System.nanoTime()
        Socket().use { socket ->
            socket.receiveBufferSize = 4_096
            socket.connect(java.net.InetSocketAddress("127.0.0.1", receiver.port))
            val ping = byteArrayOf(0x42, 0, 0, 0, 0, 0, 6, 4) + byteArrayOf(0, 6, 0, 0, 0, 0)
            val burst = ByteArrayOutputStream().apply { repeat(4_000) { write(ping) } }.toByteArray()
            assertTrue(
                runCatching {
                    socket.getOutputStream().write(ByteArray(1537 * 2 - 1) { i -> if (i == 0) 3 else 0 })
                    while (System.nanoTime() - started < 15_000_000_000) socket.getOutputStream().write(burst)
                }.isFailure,
                "切られない",
            )
        }
        assertTrue(System.nanoTime() - started < 10_000_000_000)
    }

    @Test
    fun つなぎ続けるだけの相手がいても_空きを使い切られない() {
        val receiver = receive()
        val idle = List(12) { Socket("127.0.0.1", receiver.port) }
        try {
            waitUntil("断らない") {
                idle.count { socket ->
                    socket.soTimeout = 50
                    try {
                        socket.getInputStream().read() == -1
                    } catch (_: java.net.SocketTimeoutException) {
                        false
                    } catch (_: IOException) {
                        true
                    }
                } >= 10
            }
        } finally {
            idle.forEach(Socket::close)
        }
    }

    @Test
    fun 閉じたら_送り手も切れて_番号も空く() {
        val clip = Clip.make(folder.root, VideoCodec.H264, "320x240", seconds = 10, kbps = 300)
        val receiver = receive()
        val port = receiver.port
        val sender = send(clip.file)
        waitUntil("届かない") { heard.of(Kind.VIDEO).size > 10 }
        receiver.close()
        assertTrue(sender.waitFor(10, TimeUnit.SECONDS))
        assertEquals("disconnected null", heard.events.last())
        val count = heard.frames.size
        Thread.sleep(200)
        assertEquals(count, heard.frames.size)
        RtmpReceiver("x", { true }, SystemClock, heard, listOf(port)).close()
    }

    @Test
    fun 壊れた映像の中身でも_決まった断り方しかしない() {
        val clip = Clip.make(folder.root, VideoCodec.H264, "320x240", seconds = 1, kbps = 300)
        val flv = clip.file.readBytes()
        val random = Random(11)
        repeat(20_000) {
            val media = IncomingMedia(heard)
            val from = random.nextInt(13, 2_000)
            val data = flv.copyOfRange(from, from + random.nextInt(0, 120))
            if (data.size > 2) {
                data[0] = 0x17
                data[1] = random.nextInt(2).toByte()
            }
            try {
                media.video(data, 0)
                media.audio(data.also { if (it.isNotEmpty()) it[0] = 0xAF.toByte() }, 0)
            } catch (_: UnsupportedMediaException) {
                // 断れていればよい。
            }
        }
    }

    @Test
    fun 間違いを数えるのは相手ごとで_時間がたてば許す() {
        var now = 0L
        val gate = KeyGate(object : Clock {
            override fun monotonicMs() = now

            override fun epochMs() = 0L
        })
        val rude = InetAddress.getByName("192.168.1.9")
        val polite = InetAddress.getByName("192.168.1.10")
        repeat(4) { gate.onAttempt(rude, false) }
        assertFalse(gate.isBlocked(rude))
        gate.onAttempt(rude, false)
        assertTrue(gate.isBlocked(rude))
        assertFalse(gate.isBlocked(polite))
        now = KeyGate.BLOCK_MS + 1
        assertFalse(gate.isBlocked(rude))
    }
}
