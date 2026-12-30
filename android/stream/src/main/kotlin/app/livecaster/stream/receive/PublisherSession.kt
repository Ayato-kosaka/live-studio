package app.livecaster.stream.receive

import app.livecaster.core.Clock
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.stream.rtmp.AmfException
import app.livecaster.stream.rtmp.AmfReader
import app.livecaster.stream.rtmp.AmfWriter
import app.livecaster.stream.rtmp.ByteSink
import app.livecaster.stream.rtmp.ChunkReader
import app.livecaster.stream.rtmp.ChunkStream
import app.livecaster.stream.rtmp.ChunkWriter
import app.livecaster.stream.rtmp.MessageType
import app.livecaster.stream.rtmp.ProtocolException
import app.livecaster.stream.rtmp.RtmpMessage
import app.livecaster.stream.rtmp.uint32
import java.io.BufferedInputStream
import java.io.DataInputStream
import java.io.FilterInputStream
import java.net.Socket
import java.net.SocketTimeoutException
import kotlin.random.Random

/** 送ってくる機器1台との RTMP の手順（受ける側）。[run] は、切れるか相手が終えるまで返らない。1つのスレッドだけで動く。 */
internal class PublisherSession(
    private val socket: Socket,
    private val clock: Clock,
    private val authorize: (key: String) -> Boolean,
    sink: EncodedFrameSink,
) {
    private val startedAtMs = clock.monotonicMs()
    private val input = BufferedInputStream(Guarded(), 16 * 1024)
    private val output = socket.getOutputStream()
    private val chunks = ByteSink()
    private val chunkWriter = ChunkWriter(chunks)
    private val payload = ByteSink()
    private val media = IncomingMedia(sink)

    private var receivedBytes = 0L
    private var acknowledgedBytes = 0L
    private var ackWindow = DEFAULT_ACK_WINDOW
    private var publishing = false
    private val reader = ChunkReader(input, MAX_MESSAGE_BEFORE_PUBLISH) { receivedBytes += it }

    /** 合言葉を言わないまま居座る相手を、決まった長さで切る。1バイトずつ送って時間切れを延ばすこともさせない。 */
    private inner class Guarded : FilterInputStream(socket.getInputStream()) {
        override fun read(): Int {
            limit()
            return super.read()
        }

        override fun read(target: ByteArray, from: Int, count: Int): Int {
            limit()
            return super.read(target, from, count)
        }

        private fun limit() {
            socket.soTimeout = if (publishing) {
                SILENCE_MS
            } else {
                val left = startedAtMs + HANDSHAKE_MS - clock.monotonicMs()
                if (left <= 0) throw SocketTimeoutException("手順が進まない")
                left.toInt()
            }
        }
    }

    fun run() {
        socket.tcpNoDelay = true
        handshake()
        while (true) {
            val message = reader.next()
            acknowledge()
            when (message.type) {
                MessageType.VIDEO -> if (publishing) media.video(message.payload, message.timestampMs)
                MessageType.AUDIO -> if (publishing) media.audio(message.payload, message.timestampMs)
                MessageType.COMMAND -> if (!command(AmfReader(message.payload))) return
                MessageType.COMMAND_AMF3 -> if (!command(AmfReader(message.payload, 1))) return
                MessageType.DATA -> data(message)
                MessageType.WINDOW_ACK_SIZE -> ackWindow = message.uint32().coerceAtLeast(1)
                MessageType.USER_CONTROL -> if (message.payload.size >= 6 && message.payload[1].toInt() == PING) {
                    val stamp = message.uint32(2)
                    control(MessageType.USER_CONTROL) { u16(PONG).u32(stamp) }
                }
            }
        }
    }

    private fun handshake() {
        val data = DataInputStream(input)
        if (data.readByte() != RTMP_VERSION) throw ProtocolException("version")
        val hello = ByteArray(HANDSHAKE_BYTES)
        data.readFully(hello)
        val answer = ByteArray(1 + HANDSHAKE_BYTES)
        Random.nextBytes(answer)
        answer[0] = RTMP_VERSION
        for (i in 1..8) answer[i] = 0
        output.write(answer + hello)
        data.readFully(hello)
        receivedBytes += 1 + 2 * HANDSHAKE_BYTES
    }

    /** @return 続けるか。相手が終えたら false。 */
    private fun command(amf: AmfReader): Boolean {
        val name = amf.value() as? String ?: throw ProtocolException("command")
        fun next(): Any? = if (amf.hasMore()) amf.value() else null
        val transaction = next() as? Double ?: 0.0
        next()
        when (name) {
            "connect" -> {
                control(MessageType.WINDOW_ACK_SIZE) { u32(DEFAULT_ACK_WINDOW) }
                control(MessageType.SET_PEER_BANDWIDTH) { u32(DEFAULT_ACK_WINDOW).u8(2) }
                command(
                    "_result",
                    transaction,
                    mapOf("fmsVer" to "FMS/3,0,1,123", "capabilities" to 31),
                    status("status", "NetConnection.Connect.Success"),
                )
            }
            "createStream" -> command("_result", transaction, null, STREAM_ID)
            "releaseStream", "FCPublish" -> command("_result", transaction, null, null)
            "publish" -> publish(next() as? String ?: "")
            "deleteStream", "closeStream", "FCUnpublish" -> return !publishing
        }
        return true
    }

    private fun publish(name: String) {
        if (publishing) return
        // 名前の後ろに設定を付けて送る機器がある。
        if (!authorize(name.substringBefore('?').trim('/', ' '))) {
            command("onStatus", 0.0, null, status("error", "NetStream.Publish.BadName"), onStream = true)
            throw ProtocolException("key")
        }
        publishing = true
        reader.maxMessage = MAX_MESSAGE
        control(MessageType.USER_CONTROL) { u16(STREAM_BEGIN).u32(STREAM_ID.toLong()) }
        command("onStatus", 0.0, null, status("status", "NetStream.Publish.Start"), onStream = true)
    }

    private fun data(message: RtmpMessage) {
        try {
            val amf = AmfReader(message.payload)
            while (amf.hasMore()) (amf.value() as? Map<*, *>)?.let(media::metadata)
        } catch (_: AmfException) {
            // 飾りの情報なので、読めなくても映像は受けられる。
        }
    }

    private fun acknowledge() {
        if (receivedBytes - acknowledgedBytes < ackWindow) return
        acknowledgedBytes = receivedBytes
        control(MessageType.ACKNOWLEDGEMENT) { u32(receivedBytes and 0xFFFF_FFFFL) }
    }

    private fun status(level: String, code: String) =
        mapOf("level" to level, "code" to code, "description" to code, "objectEncoding" to 0)

    private fun command(name: String, transaction: Double, vararg arguments: Any?, onStream: Boolean = false) {
        payload.clear()
        val amf = AmfWriter(payload).value(name).value(transaction)
        arguments.forEach(amf::value)
        send(ChunkStream.COMMAND, MessageType.COMMAND, if (onStream) STREAM_ID else 0)
    }

    private inline fun control(type: Int, fill: ByteSink.() -> Unit) {
        payload.clear()
        payload.fill()
        send(ChunkStream.CONTROL, type, 0)
    }

    private fun send(chunkStream: Int, type: Int, streamId: Int) {
        chunks.clear()
        chunkWriter.message(chunkStream, type, streamId, 0, payload.array, payload.size)
        output.write(chunks.array, 0, chunks.size)
    }

    companion object {
        /** 合言葉を言うまでの長さ。 */
        const val HANDSHAKE_MS = 5_000L

        private const val RTMP_VERSION: Byte = 3
        private const val HANDSHAKE_BYTES = 1536

        /** これだけ何も届かなければ切れたとみなす。電波の切れは、相手からの知らせが来ないため。 */
        private const val SILENCE_MS = 5_000
        private const val DEFAULT_ACK_WINDOW = 2_500_000L
        private const val MAX_MESSAGE_BEFORE_PUBLISH = 64 * 1024

        /** 1080p の最初の1枚が収まる大きさ。 */
        private const val MAX_MESSAGE = 4 shl 20
        private const val STREAM_ID = 1
        private const val STREAM_BEGIN = 0
        private const val PING = 6
        private const val PONG = 7
    }
}
