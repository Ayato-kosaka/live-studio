package app.livecaster.stream.rtmp

import app.livecaster.core.Clock
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.stream.PublishFailure
import app.livecaster.stream.PublishLink
import app.livecaster.stream.PublishTarget
import java.io.BufferedInputStream
import java.io.DataInputStream
import java.io.EOFException
import java.io.IOException
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket
import java.net.SocketException
import java.net.URI
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import kotlin.random.Random

/** RTMP・RTMPS の接続1本。 */
internal class RtmpLink(
    private val clock: Clock,
    private val tls: SSLSocketFactory,
    private val onBytesSent: (Int) -> Unit,
) : PublishLink {
    private val writeLock = Any()
    private val chunks = ByteSink(64 * 1024)
    private val chunkWriter = ChunkWriter(chunks)
    private val payloadBytes = ByteSink(64 * 1024)
    private val payload = FlvPayload(payloadBytes)

    /** 中断に使うのは、暗号化の内側ではなくこちら。暗号化の側は、書き込みが詰まっていると閉じるのも待たされる。 */
    @Volatile private var raw: Socket? = null
    @Volatile private var aborted = false
    @Volatile private var finishing = false
    @Volatile private var writingSinceMs = NOT_WRITING

    private lateinit var socket: Socket
    private lateinit var output: OutputStream
    private lateinit var reader: ChunkReader
    private lateinit var streamKey: String
    private var streamId = 0

    private var receivedBytes = 0L
    private var acknowledgedBytes = 0L
    private var ackWindow = DEFAULT_ACK_WINDOW

    override suspend fun open(target: PublishTarget, codec: VideoCodec) = guarded {
        val url = URI(target.url)
        val secure = url.scheme.equals("rtmps", ignoreCase = true)
        val host = url.host ?: throw PublishException(PublishFailure.NETWORK, "no-host")
        val port = if (url.port > 0) url.port else if (secure) 443 else 1935
        streamKey = target.streamKey.value.trim()

        val connected = connect(host, port)
        socket = if (secure) secure(connected, host, port) else connected
        output = socket.getOutputStream()
        val input = BufferedInputStream(socket.getInputStream(), 4096)
        handshake(DataInputStream(input))
        reader = ChunkReader(input) { receivedBytes += it }

        val app = listOfNotNull(url.rawPath, url.rawQuery).joinToString("?").trim('/')
        val authority = if (':' in host && !host.startsWith("[")) "[$host]" else host
        startPublishing(app, tcUrl = "${url.scheme}://$authority:$port/$app", codec)
    }

    private fun connect(host: String, port: Int): Socket {
        val addresses = InetAddress.getAllByName(host)
        var lastFailure: IOException? = null
        for (address in addresses) {
            val candidate = Socket()
            raw = candidate
            if (aborted) candidate.close()
            try {
                // 端末の中に溜まる分は送信待ちとして数えられない。溜まりすぎると回線の細りに気づくのが遅れるので小さくする。
                candidate.sendBufferSize = SEND_BUFFER_BYTES
                candidate.tcpNoDelay = true
                candidate.keepAlive = true
                candidate.connect(InetSocketAddress(address, port), CONNECT_TIMEOUT_MS)
                return candidate
            } catch (e: IOException) {
                candidate.close()
                if (aborted) throw e
                lastFailure = e
            }
        }
        throw lastFailure ?: IOException("宛先が無い")
    }

    private fun secure(plain: Socket, host: String, port: Int): Socket {
        val socket = tls.createSocket(plain, host, port, true) as SSLSocket
        // これを付けないと、証明書が正しくても「別のサーバーの証明書」を通してしまう。
        socket.sslParameters = socket.sslParameters.apply { endpointIdentificationAlgorithm = "HTTPS" }
        socket.startHandshake()
        return socket
    }

    private fun handshake(input: DataInputStream) {
        val hello = ByteArray(1 + HANDSHAKE_BYTES)
        Random.nextBytes(hello)
        hello[0] = RTMP_VERSION
        for (i in 1..8) hello[i] = 0
        write(hello, hello.size)

        val answer = ByteArray(1 + HANDSHAKE_BYTES)
        input.readFully(answer)
        if (answer[0] != RTMP_VERSION) throw ProtocolException("version")
        write(answer.copyOfRange(1, answer.size), HANDSHAKE_BYTES)
        input.readFully(ByteArray(HANDSHAKE_BYTES))
    }

    private fun startPublishing(app: String, tcUrl: String, codec: VideoCodec) {
        val connection = linkedMapOf<String, Any?>(
            "app" to app,
            "type" to "nonprivate",
            "flashVer" to "FMLE/3.0 (compatible; LiveCaster)",
            "tcUrl" to tcUrl,
        )
        if (codec == VideoCodec.HEVC) connection["fourCcList"] = listOf("hvc1")
        command("connect", 1, connection)
        awaitResult(1)

        write(ChunkStream.CONTROL, MessageType.SET_CHUNK_SIZE) { u32(CHUNK_BYTES.toLong()) }
        chunkWriter.chunkSize = CHUNK_BYTES
        command("releaseStream", 2, null, streamKey)
        command("FCPublish", 3, null, streamKey)
        command("createStream", 4, null)
        val id = awaitResult(4) as? Double ?: throw ProtocolException("stream-id")
        streamId = id.toInt()

        command("publish", 5, null, streamKey, "live", onStream = true)
        try {
            while (true) {
                val (name, _, _, info) = readCommand()
                if (name == "onStatus" && checkStatus(info) == "NetStream.Publish.Start") return
            }
        } catch (e: EOFException) {
            // 鍵が違うとき、理由を言わずに閉じるサーバーがある。鍵を渡した後に行儀よく閉じられたら、断られたとみなす。
            throw PublishException(PublishFailure.REJECTED, "closed-after-publish", e)
        }
    }

    /** 番号 [transaction] の答えを待つ。それより前の、答えを使わない命令への返事は読み飛ばす。 */
    private fun awaitResult(transaction: Int): Any? {
        while (true) {
            val (name, number, _, info) = readCommand()
            when {
                name == "onStatus" -> checkStatus(info)
                number != transaction.toDouble() -> Unit
                name == "_result" -> return info
                name == "_error" -> throw rejected(info)
            }
        }
    }

    /** 失敗の知らせなら投げる。 */
    private fun checkStatus(info: Any?): String {
        val code = safeStatusCode((info as? Map<*, *>)?.get("code"), streamKey)
        if ((info as? Map<*, *>)?.get("level") == "error" || code in ENDED) throw rejected(info)
        return code
    }

    private fun rejected(info: Any?) =
        PublishException(PublishFailure.REJECTED, safeStatusCode((info as? Map<*, *>)?.get("code"), streamKey))

    private data class Reply(val name: String, val transaction: Double?, val detail: Any?, val info: Any?)

    private fun readCommand(): Reply {
        while (true) {
            val message = reader.next()
            val start = when (message.type) {
                MessageType.COMMAND -> 0
                MessageType.COMMAND_AMF3 -> 1
                else -> {
                    handleControl(message)
                    continue
                }
            }
            val amf = AmfReader(message.payload, start)
            val name = amf.value() as? String ?: throw ProtocolException("command")
            fun next(): Any? = if (amf.hasMore()) amf.value() else null
            return Reply(name, next() as? Double, next(), next())
        }
    }

    private fun handleControl(message: RtmpMessage) {
        when (message.type) {
            MessageType.WINDOW_ACK_SIZE -> ackWindow = message.uint32().coerceAtLeast(1)
            MessageType.SET_PEER_BANDWIDTH -> {
                val window = message.uint32()
                write(ChunkStream.CONTROL, MessageType.WINDOW_ACK_SIZE) { u32(window) }
            }
            MessageType.USER_CONTROL -> if (message.payload.size >= 6 && message.payload[1].toInt() == PING) {
                val stamp = message.uint32(2)
                write(ChunkStream.CONTROL, MessageType.USER_CONTROL) { u16(PONG).u32(stamp) }
            }
        }
        if (receivedBytes - acknowledgedBytes >= ackWindow) {
            acknowledgedBytes = receivedBytes
            write(ChunkStream.CONTROL, MessageType.ACKNOWLEDGEMENT) { u32(receivedBytes and 0xFFFF_FFFFL) }
        }
    }

    override suspend fun readUntilClosed() = guarded {
        try {
            while (true) {
                try {
                    val (name, _, _, info) = readCommand()
                    if (name == "onStatus" && !finishing) checkStatus(info)
                } catch (_: AmfException) {
                    // 送れているあいだは、読めない知らせが1つ来ただけで切らない。
                }
            }
        } catch (e: IOException) {
            if (!finishing || aborted) throw e
        }
    }

    override suspend fun sendFormats(
        video: VideoFormat?,
        audio: AudioFormat?,
        newVideo: VideoFormat?,
        newAudio: AudioFormat?,
        timestampMs: Long,
    ) = guarded {
        // 時刻の付いたメタデータを、字幕とみなす受け手がある。
        media(ChunkStream.COMMAND, MessageType.DATA, 0) { metadata(video, audio) }
        if (newVideo != null) media(ChunkStream.VIDEO, MessageType.VIDEO, timestampMs) { videoHeader(newVideo) }
        if (newAudio != null) media(ChunkStream.AUDIO, MessageType.AUDIO, timestampMs) { audioHeader(newAudio) }
    }

    override suspend fun sendFrame(frame: EncodedFrame, codec: VideoCodec, timestampMs: Long) = guarded {
        when (frame.kind) {
            EncodedFrame.Kind.VIDEO -> media(ChunkStream.VIDEO, MessageType.VIDEO, timestampMs) {
                if (!video(frame, codec)) return@guarded
            }
            EncodedFrame.Kind.AUDIO -> media(ChunkStream.AUDIO, MessageType.AUDIO, timestampMs) { audio(frame) }
        }
    }

    private inline fun media(chunkStream: Int, type: Int, timestampMs: Long, fill: FlvPayload.() -> Unit) {
        synchronized(writeLock) {
            payloadBytes.clear()
            payload.fill()
            flushMessage(chunkStream, type, streamId, timestampMs)
        }
    }

    private inline fun write(chunkStream: Int, type: Int, fill: ByteSink.() -> Unit) {
        synchronized(writeLock) {
            payloadBytes.clear()
            payloadBytes.fill()
            flushMessage(chunkStream, type, 0, 0)
        }
    }

    private fun command(name: String, transaction: Int, vararg arguments: Any?, onStream: Boolean = false) {
        synchronized(writeLock) {
            payloadBytes.clear()
            val amf = AmfWriter(payloadBytes).value(name).value(transaction)
            arguments.forEach(amf::value)
            flushMessage(ChunkStream.COMMAND, MessageType.COMMAND, if (onStream) streamId else 0, 0)
        }
    }

    private fun flushMessage(chunkStream: Int, type: Int, streamId: Int, timestampMs: Long) {
        chunks.clear()
        chunkWriter.message(chunkStream, type, streamId, timestampMs, payloadBytes.array, payloadBytes.size)
        write(chunks.array, chunks.size)
    }

    /** 小分けにして書く。細い回線でも、少しずつ進んでいることと、詰まって動かないことを見分けるため。 */
    private fun write(bytes: ByteArray, length: Int) {
        try {
            var at = 0
            while (at < length) {
                writingSinceMs = clock.monotonicMs()
                val count = minOf(WRITE_PIECE_BYTES, length - at)
                output.write(bytes, at, count)
                at += count
                onBytesSent(count)
            }
        } finally {
            writingSinceMs = NOT_WRITING
        }
    }

    override suspend fun finish() = guarded {
        finishing = true
        command("FCUnpublish", 6, null, streamKey)
        command("deleteStream", 7, null, streamId)
        // 暗号化の側は片方だけ閉じる操作に対応しない端末があるので、終わりの印を送って両方閉じる。
        if (socket is SSLSocket) socket.close() else socket.shutdownOutput()
    }

    override fun blockedMs(): Long {
        val since = writingSinceMs
        return if (since == NOT_WRITING) 0 else clock.monotonicMs() - since
    }

    override fun isGone(): Boolean {
        val local = raw?.localAddress ?: return false
        if (local.isAnyLocalAddress) return false
        return try {
            NetworkInterface.getByInetAddress(local) == null
        } catch (_: SocketException) {
            false
        }
    }

    override fun abort() {
        aborted = true
        try {
            raw?.close()
        } catch (_: IOException) {
            // 手放すだけなので、閉じ損ねても困ることが無い。
        }
    }

    private inline fun guarded(block: () -> Unit) {
        try {
            block()
        } catch (e: Exception) {
            throw e.toPublishException()
        }
    }

    private companion object {
        const val RTMP_VERSION: Byte = 3
        const val HANDSHAKE_BYTES = 1536
        const val CONNECT_TIMEOUT_MS = 8_000
        const val SEND_BUFFER_BYTES = 256 * 1024
        const val WRITE_PIECE_BYTES = 16 * 1024
        const val CHUNK_BYTES = 4096
        const val DEFAULT_ACK_WINDOW = 2_500_000L
        const val NOT_WRITING = -1L
        const val PING = 6
        const val PONG = 7

        /** 相手の側で配信が終わったという知らせ。 */
        val ENDED = setOf("NetStream.Unpublish.Success", "NetConnection.Connect.Closed", "NetConnection.Connect.Rejected")
    }
}
