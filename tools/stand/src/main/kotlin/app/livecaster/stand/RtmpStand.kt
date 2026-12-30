package app.livecaster.stand

import app.livecaster.stream.e2e.Receiver
import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.concurrent.thread

/** 映像の入口に起きたこと。 */
interface IngestListener {
    /** 配信キーが届いた。false を返すと断る（本物と同じく、知らないキーでは受けない）。 */
    fun onPublish(key: String): Boolean

    fun onClosed(key: String)
}

/**
 * 何度つなぎ直しても受ける RTMP の入口。
 *
 * ffmpeg の受信は1本受けると終わるので、つながるたびに新しい ffmpeg を立てて中継する。届いた映像は、つながった順に `part-1.flv` から書く。
 */
class RtmpStand(private val directory: File, port: Int, private val listener: IngestListener) : AutoCloseable {
    private class Connection(val client: Socket, val receiver: Receiver) {
        @Volatile var key: String? = null
    }

    private val server = ServerSocket(port, BACKLOG, InetAddress.getByName("127.0.0.1"))
    private val connections = CopyOnWriteArrayList<Connection>()
    private val parts = CopyOnWriteArrayList<Receiver>()

    /** 圏外のつもり。つないでもすぐ切る。 */
    @Volatile private var isDown = false

    val port: Int get() = server.localPort

    init {
        directory.mkdirs()
        thread(isDaemon = true, name = "rtmp-stand") {
            while (!server.isClosed) {
                val client = try {
                    server.accept()
                } catch (_: IOException) {
                    break
                }
                if (isDown) client.close() else thread(isDaemon = true) { serve(client) }
            }
        }
    }

    private fun serve(client: Socket) {
        val upstreamPort = ServerSocket(0).use { it.localPort }
        val receiver = Receiver(upstreamPort, File(directory, "part-${parts.size + 1}.flv"))
        val connection = Connection(client, receiver)
        connections += connection
        try {
            Socket("127.0.0.1", upstreamPort).use { upstream ->
                val back = thread(isDaemon = true) {
                    try {
                        upstream.getInputStream().copyTo(client.getOutputStream())
                    } catch (_: IOException) {
                        // どちらかが切った。
                    }
                }
                forward(connection, upstream)
                upstream.shutdownOutput()
                back.join(1_000)
            }
        } catch (_: IOException) {
            // 切れる試験なので、ふつうに起きる。
        } finally {
            client.close()
            connections -= connection
            connection.key?.let(listener::onClosed)
        }
    }

    private fun forward(connection: Connection, upstream: Socket) {
        val input = connection.client.getInputStream()
        val output = upstream.getOutputStream()
        val buffer = ByteArray(16 * 1024)
        var opening = ByteArray(0)
        while (true) {
            val count = try {
                input.read(buffer)
            } catch (_: IOException) {
                // 予告なしに切れた。そこまでに届いた分は、受信サーバーに書き終わらせる。
                return
            }
            if (count < 0) return
            if (connection.key == null) {
                opening += buffer.copyOf(count)
                val key = publishedKey(opening)
                if (key == null && opening.size > MAX_OPENING) throw IOException("配信キーが届かない")
                if (key != null) {
                    if (!listener.onPublish(key)) throw IOException("知らない配信キー")
                    connection.key = key
                    parts += connection.receiver
                }
            }
            output.write(buffer, 0, count)
        }
    }

    /** いまの接続を切り、[up] を呼ぶまでつながせない。 */
    fun down() {
        isDown = true
        connections.forEach { it.client.close() }
    }

    fun up() {
        isDown = false
    }

    val isReceiving: Boolean get() = connections.any { it.key != null }

    /** 送る側が終えて、書き終わるのを待ってから返す。 */
    fun finishedParts(): List<File> {
        parts.forEach { it.awaitEnd() }
        return parts.map { it.file }
    }

    override fun close() {
        server.close()
        connections.forEach { it.client.close() }
        (connections.map { it.receiver } + parts).toSet().forEach { it.close() }
    }

    companion object {
        private const val BACKLOG = 50

        /** 握手（3,073 バイト）と、publish までの命令が収まる長さ。 */
        private const val MAX_OPENING = 64 * 1024

        /** AMF0 の `"publish", 番号, null, 配信キー` を探す。暗号化していない試験用の接続だから読める。 */
        internal fun publishedKey(bytes: ByteArray): String? {
            val name = byteArrayOf(2, 0, 7) + "publish".encodeToByteArray()
            val at = (0..bytes.size - name.size).firstOrNull { start -> name.indices.all { bytes[start + it] == name[it] } } ?: return null
            // 番号（1 + 8 バイト）と null（1 バイト）の後ろに、文字列（種類 1・長さ 2）。
            val text = at + name.size + 9 + 1
            if (bytes.size < text + 3 || bytes[text].toInt() != 2) return null
            val length = (bytes[text + 1].toInt() and 0xFF shl 8) or (bytes[text + 2].toInt() and 0xFF)
            return if (bytes.size < text + 3 + length) null else bytes.decodeToString(text + 3, text + 3 + length)
        }
    }
}
