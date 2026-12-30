package app.livecaster.stream.rtmp

import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.stream.PublishFailure
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.EOFException
import java.net.SocketException
import java.security.cert.CertificateException
import javax.net.ssl.SSLException
import javax.net.ssl.SSLHandshakeException
import kotlin.random.Random
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse

class WireTest {
    private fun hex(vararg bytes: Int) = ByteArray(bytes.size) { bytes[it].toByte() }

    @Test
    fun 命令は書いた通りに読み戻せる() {
        val values = listOf(
            "connect", 1.0, true, null, "あ".repeat(30_000),
            mapOf("app" to "live2", "fourCcList" to listOf("hvc1"), "入れ子" to mapOf("a" to 1.0)),
        )
        val out = ByteSink()
        values.forEach(AmfWriter(out)::value)
        val reader = AmfReader(out.toByteArray())
        assertEquals(values, List(values.size) { reader.value() })
        assertFalse(reader.hasMore())
    }

    @Test
    fun 壊れた命令は決まった例外で断る() {
        val bad = listOf(
            hex(),
            hex(0x02, 0xFF, 0xFF, 0x41),
            hex(0x0A, 0x7F, 0xFF, 0xFF, 0xFF),
            hex(0x0C, 0xFF, 0xFF, 0xFF, 0xFF),
            hex(0x77),
            hex(0x03, 0x00, 0x01, 0x41),
            ByteArray(100) { if (it % 4 == 0) 0x03 else if (it % 4 == 2) 1 else 0 },
        )
        for (data in bad) assertFailsWith<AmfException> { AmfReader(data).value() }
        val random = Random(3)
        repeat(20_000) {
            try {
                AmfReader(random.nextBytes(random.nextInt(40))).value()
            } catch (_: AmfException) {
                // 断れていればよい。ほかの例外やメモリ不足は試験の失敗になる。
            }
        }
    }

    @Test
    fun チャンクは_長さと切れ目と時刻の大きさによらず元に戻る() {
        val out = ByteSink()
        val writer = ChunkWriter(out)
        val random = Random(5)
        val sent = mutableListOf<Pair<Int, ByteArray>>()
        fun send(stream: Int, type: Int, atMs: Long, size: Int) {
            val payload = random.nextBytes(size)
            writer.message(stream, type, 1, atMs, payload, size)
            sent += type to payload
        }
        val size = ByteSink().u32(4096)
        for (length in listOf(0, 1, 127, 128, 129, 256, 1000)) send(ChunkStream.COMMAND, 20, 0, length)
        writer.message(ChunkStream.CONTROL, MessageType.SET_CHUNK_SIZE, 0, 0, size.array, size.size)
        writer.chunkSize = 4096
        // 24ビットの境目（約4時間39分）・32ビットの折り返し・戻った時刻・大きな間隔。
        for (at in listOf(0L, 33, 16_777_214, 16_777_215, 16_777_216, 86_400_000, 90, 40_000_000, 4_294_967_296 + 5)) {
            send(ChunkStream.VIDEO, 9, at, 10_000)
            send(ChunkStream.AUDIO, 8, at, 300)
        }
        var read = 0
        val reader = ChunkReader(ByteArrayInputStream(out.toByteArray())) { read += it }
        for ((type, payload) in sent) {
            val message = reader.next()
            assertEquals(type, message.type)
            assertContentEquals(payload, message.payload)
        }
        assertFailsWith<EOFException> { reader.next() }
        assertEquals(out.size, read)
    }

    @Test
    fun 四時間三十九分を過ぎた時刻は拡張の欄に_続きのチャンクにも書く() {
        val out = ByteSink()
        ChunkWriter(out).message(ChunkStream.VIDEO, 9, 1, 16_777_215, ByteArray(129), 129)
        val bytes = out.toByteArray()
        assertContentEquals(
            hex(0x06, 0xFF, 0xFF, 0xFF, 0, 0, 129, 9, 1, 0, 0, 0, 0x00, 0xFF, 0xFF, 0xFF),
            bytes.copyOf(16),
        )
        assertContentEquals(hex(0xC6, 0x00, 0xFF, 0xFF, 0xFF, 0), bytes.copyOfRange(16 + 128, bytes.size))
    }

    @Test
    fun 相手が嘘の長さを言っても_メモリを取られず断る() {
        assertFailsWith<ProtocolException> {
            ChunkReader(ByteArrayInputStream(hex(3, 0, 0, 0, 0xFF, 0xFF, 0xFF, 20, 0, 0, 0, 0))).next()
        }
        assertFailsWith<ProtocolException> { ChunkReader(ByteArrayInputStream(hex(0xC3))).next() }
        assertFailsWith<ProtocolException> {
            ChunkReader(ByteArrayInputStream(hex(2, 0, 0, 0, 0, 0, 4, 1, 0, 0, 0, 0, 0, 0, 0, 0))).next()
        }
    }

    @Test
    fun 絵は開始符号を長さに直し_形と区切りの印を外して書く() {
        val data = hex(0, 0, 0, 1, 0x09, 0xF0, 0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x06, 5, 0, 0, 0, 0, 1, 0x65, 0, 0, 3, 1, 7)
        val out = ByteSink()
        FlvPayload(out).video(EncodedFrame(EncodedFrame.Kind.VIDEO, data, 0, true), VideoCodec.H264)
        assertContentEquals(
            hex(0x17, 1, 0, 0, 0, 0, 0, 0, 2, 0x06, 5, 0, 0, 0, 6, 0x65, 0, 0, 3, 1, 7),
            out.toByteArray(),
        )
        assertFalse(
            FlvPayload(out).video(EncodedFrame(EncodedFrame.Kind.VIDEO, hex(0, 0, 0, 1, 9, 0xF0), 0, false), VideoCodec.H264),
        )
    }

    @Test
    fun 失敗の理由を_証明書と回線に分ける() {
        val tls = listOf(
            SSLHandshakeException("x").initCause(CertificateException("x")),
            SSLException("Unsupported or unrecognized SSL message"),
        )
        val network = listOf(
            SSLHandshakeException("x").initCause(EOFException("x")),
            SSLException("x", SocketException("Connection reset")),
            SocketException("x"),
            IllegalStateException("x"),
        )
        for (e in tls) assertEquals(PublishFailure.TLS, e.toPublishException().failure)
        for (e in network) assertEquals(PublishFailure.NETWORK, e.toPublishException().failure)
    }

    @Test
    fun 相手の状態コードに鍵や文が混ざっていたら残さない() {
        assertEquals("NetStream.Publish.BadName", safeStatusCode("NetStream.Publish.BadName", "abcd"))
        assertEquals("unreadable-code", safeStatusCode("NetStream.abcd", "abcd"))
        assertEquals("unreadable-code", safeStatusCode("stream abcd-1234 rejected", "zzzz"))
        assertEquals("no-code", safeStatusCode(null, "abcd"))
    }
}
