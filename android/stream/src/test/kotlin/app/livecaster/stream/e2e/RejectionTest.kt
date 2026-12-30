package app.livecaster.stream.e2e

import app.livecaster.core.Clock
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.youtube.Secret
import app.livecaster.stream.PublishFailure
import app.livecaster.stream.PublishState
import app.livecaster.stream.PublishTarget
import app.livecaster.stream.ReconnectPolicy
import app.livecaster.stream.RtmpStreamPublisher
import app.livecaster.stream.audioFormat
import app.livecaster.stream.rtmp.AmfReader
import app.livecaster.stream.rtmp.AmfWriter
import app.livecaster.stream.rtmp.ByteSink
import app.livecaster.stream.rtmp.ChunkReader
import app.livecaster.stream.rtmp.ChunkWriter
import app.livecaster.stream.rtmp.MessageType
import app.livecaster.stream.rtmp.PublishException
import app.livecaster.stream.rtmp.RtmpLink
import app.livecaster.stream.rtmp.uint32
import app.livecaster.stream.videoFormat
import app.livecaster.stream.videoFrame
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.IOException
import java.io.OutputStream
import java.io.PrintStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.logging.Handler
import java.util.logging.Level
import java.util.logging.LogRecord
import java.util.logging.Logger
import javax.net.ssl.SSLSocketFactory
import kotlin.concurrent.thread
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

/** 断る・乱暴に切る・知らせを送ってくるサーバー。本物のサーバーでは起こしにくい返し方を、手順の途中から真似る。 */
class RejectionTest {
    private enum class Manner { REJECT_AT_CONNECT, REJECT_AT_PUBLISH, CLOSE_AT_PUBLISH, CLOSE_AT_START, CHATTY }

    private class RudeServer(private val manner: Manner) : AutoCloseable {
        private val server = ServerSocket(0, 5, InetAddress.getByName("127.0.0.1"))
        val port = server.localPort
        val received = CopyOnWriteArrayList<String>()

        init {
            thread(isDaemon = true) {
                try {
                    while (true) server.accept().use(::serve)
                } catch (_: IOException) {
                    // 閉じたら終わり。
                }
            }
        }

        private fun serve(socket: Socket) {
            if (manner == Manner.CLOSE_AT_START) return
            try {
                val input = DataInputStream(socket.getInputStream())
                val output = socket.getOutputStream()
                val hello = ByteArray(1537).also(input::readFully)
                output.write(byteArrayOf(3) + ByteArray(1536) + hello.copyOfRange(1, 1537))
                input.readFully(ByteArray(1536))
                val reader = ChunkReader(input)
                val chunks = Reply(output)
                while (true) {
                    val message = reader.next()
                    if (message.type == MessageType.USER_CONTROL) received += "control:${message.payload[1]}:${message.uint32(2)}"
                    if (message.type != MessageType.COMMAND) {
                        received += "type:${message.type}"
                        continue
                    }
                    val amf = AmfReader(message.payload)
                    val name = amf.value() as String
                    val transaction = amf.value()
                    received += name
                    when (name) {
                        "connect" -> if (manner == Manner.REJECT_AT_CONNECT) {
                            chunks.command("_error", transaction, null, error("NetConnection.Connect.Rejected"))
                        } else {
                            chunks.control(MessageType.WINDOW_ACK_SIZE) { u32(100) }
                            chunks.control(MessageType.SET_PEER_BANDWIDTH) { u32(2_500_000).u8(2) }
                            chunks.command("_result", transaction, mapOf("fmsVer" to "x"), mapOf("level" to "status"))
                        }
                        "releaseStream" -> chunks.command("_error", transaction, null, error("NetStream.NotFound"))
                        "createStream" -> chunks.command("_result", transaction, null, 1)
                        "publish" -> when (manner) {
                            Manner.CLOSE_AT_PUBLISH -> return
                            Manner.CHATTY -> {
                                chunks.command("onFCPublish", 0, null, mapOf("code" to "NetStream.Publish.Start"))
                                val start = mapOf("level" to "status", "code" to "NetStream.Publish.Start")
                                chunks.command("onStatus", 0, null, start)
                                chunks.control(MessageType.USER_CONTROL) { u16(6).u32(1234) }
                                chunks.control(MessageType.COMMAND) { u8(0x77).u8(0x77) }
                            }
                            else -> chunks.command("onStatus", 0, null, error("NetStream.Publish.BadName"))
                        }
                    }
                }
            } catch (_: IOException) {
                // 相手が閉じた。
            }
        }

        /** 本物のサーバーにも、説明の文に鍵を入れて返すものがある。 */
        private fun error(code: String) = mapOf("level" to "error", "code" to code, "description" to "stream $KEY is bad")

        private class Reply(private val output: OutputStream) {
            private val out = ByteSink()
            private val writer = ChunkWriter(out)

            fun command(vararg values: Any?) = control(MessageType.COMMAND) { values.forEach(AmfWriter(this)::value) }

            fun control(type: Int, fill: ByteSink.() -> Unit) {
                val payload = ByteSink().apply(fill)
                out.clear()
                writer.message(if (type == MessageType.COMMAND) 3 else 2, type, 0, 0, payload.array, payload.size)
                output.write(out.array, 0, out.size)
            }
        }

        override fun close() = server.close()
    }

    private val clock = object : Clock {
        override fun monotonicMs() = System.nanoTime() / 1_000_000

        override fun epochMs() = System.currentTimeMillis()
    }

    private fun target(port: Int) = PublishTarget("rtmp://127.0.0.1:$port/live2", Secret(KEY))

    private fun openOnce(port: Int): PublishException = runBlocking {
        val link = RtmpLink(clock, SSLSocketFactory.getDefault() as SSLSocketFactory) {}
        try {
            assertFailsWith<PublishException> { link.open(target(port), VideoCodec.H264) }
        } finally {
            link.abort()
        }
    }

    @Test
    fun 断られ方によらず断られたと分かり_手順の前に切れたら回線のせいにする() {
        val expected = mapOf(
            Manner.REJECT_AT_CONNECT to (PublishFailure.REJECTED to "NetConnection.Connect.Rejected"),
            Manner.REJECT_AT_PUBLISH to (PublishFailure.REJECTED to "NetStream.Publish.BadName"),
            Manner.CLOSE_AT_PUBLISH to (PublishFailure.REJECTED to "closed-after-publish"),
        )
        for ((manner, answer) in expected) {
            RudeServer(manner).use { server ->
                val error = openOnce(server.port)
                assertEquals(answer, error.failure to error.reason, "$manner")
            }
        }
        RudeServer(Manner.CLOSE_AT_START).use { assertEquals(PublishFailure.NETWORK, openOnce(it.port).failure) }
        val nobody = ServerSocket(0).use { it.localPort }
        assertEquals(PublishFailure.NETWORK, openOnce(nobody).failure)
    }

    @Test
    fun 配信キーは_例外の文にも状態にもログにも標準出力にも出ない() {
        val written = ByteArrayOutputStream()
        val capture = PrintStream(written, true)
        val handler = object : Handler() {
            override fun publish(record: LogRecord) = capture.println("${record.message} ${record.parameters?.toList()} ${record.thrown}")

            override fun flush() = Unit

            override fun close() = Unit
        }
        val root = Logger.getLogger("")
        val (out, err) = System.out to System.err
        val level = root.level
        System.setOut(capture)
        System.setErr(capture)
        root.addHandler(handler)
        root.level = Level.ALL
        try {
            capture.println("試験が効いている印")
            for (manner in Manner.entries) {
                RudeServer(manner).use { server ->
                    if (manner != Manner.CHATTY) openOnce(server.port).printStackTrace(capture)
                    runBlocking {
                        val publisher = RtmpStreamPublisher(clock)
                        val target = target(server.port)
                        publisher.start(target, ReconnectPolicy(initialDelayMs = 100))
                        val state = withTimeout(10_000) { publisher.state.first { it != PublishState.Connecting } }
                        capture.println("$state $target $publisher ${publisher.stats.value}")
                        publisher.close()
                    }
                }
            }
            val pasted = PublishTarget("rtmps://a.example/live2/$KEY", Secret(KEY))
            capture.println(pasted)
            capture.println(assertFailsWith<IllegalArgumentException> { PublishTarget("https://a.example/$KEY", Secret(KEY)) })
        } finally {
            System.setOut(out)
            System.setErr(err)
            root.removeHandler(handler)
            root.level = level
        }
        val text = written.toString()
        assertContains(text, "試験が効いている印")
        assertContains(text, "NetStream.Publish.BadName")
        assertContains(text, "Failed(cause=REJECTED)")
        assertFalse(KEY in text, "配信キーが出ている")
    }

    @Test
    fun 相手の知らせに答え_読めない知らせでは切らない() = runBlocking {
        RudeServer(Manner.CHATTY).use { server ->
            val publisher = RtmpStreamPublisher(clock)
            try {
                publisher.onVideoFormat(videoFormat())
                publisher.onAudioFormat(audioFormat())
                publisher.start(target(server.port))
                withTimeout(10_000) { publisher.state.first { it is PublishState.Live } }
                publisher.onFrame(videoFrame(0, key = true))
                waitUntil("${server.received}") { "control:7:1234" in server.received && "type:9" in server.received }
                assertTrue("type:${MessageType.ACKNOWLEDGEMENT}" in server.received, "受け取りの返事")
                assertTrue("type:${MessageType.WINDOW_ACK_SIZE}" in server.received)
                Thread.sleep(300)
                assertIs<PublishState.Live>(publisher.state.value)
                publisher.stop()
                waitUntil("${server.received}") { "deleteStream" in server.received }
                assertTrue(server.received.indexOf("FCUnpublish") < server.received.indexOf("deleteStream"))
            } finally {
                publisher.close()
            }
        }
    }

    private companion object {
        const val KEY = "abcd-1234-secret-efgh"
    }
}
