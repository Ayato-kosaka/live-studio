package app.livecaster.fakeyt

import java.io.BufferedInputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketException
import java.net.URLDecoder
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * 試験用の小さな HTTP/1.1 サーバー。
 *
 * JDK 付属の `com.sun.net.httpserver` は Android に無い。エミュレーターの E2E で端末の中に組み込めるように、`java.net` だけで書く。
 * 途中で切る・少しずつ返す、を思いどおりに起こすためでもある。
 */
class MiniHttpServer(private val handler: (Exchange) -> Unit) : AutoCloseable {
    private val socket = ServerSocket()
    private val open = ConcurrentHashMap.newKeySet<Socket>()
    private val threads = Executors.newCachedThreadPool { task -> Thread(task, "fakeyt").apply { isDaemon = true } }

    val port: Int get() = socket.localPort

    /** [port] が 0 なら空いているところ。自分の機械の中からだけ受ける。 */
    fun start(port: Int) {
        socket.reuseAddress = true
        socket.bind(java.net.InetSocketAddress(InetAddress.getByName("127.0.0.1"), port))
        threads.execute {
            while (!socket.isClosed) {
                val client = try {
                    socket.accept()
                } catch (_: SocketException) {
                    break
                }
                client.tcpNoDelay = true
                open += client
                threads.execute { serve(client) }
            }
        }
    }

    private fun serve(client: Socket) {
        try {
            client.use {
                val input = BufferedInputStream(client.getInputStream())
                val output = client.getOutputStream()
                while (true) {
                    val exchange = readRequest(input, output, client) ?: break
                    handler(exchange)
                    if (exchange.aborted) break
                }
            }
        } catch (_: IOException) {
            // 相手が切った。試験ではふつうに起きる。
        } finally {
            open -= client
        }
    }

    private fun readRequest(input: InputStream, output: OutputStream, client: Socket): Exchange? {
        val (method, target) = readLine(input)?.split(' ')?.takeIf { it.size == 3 } ?: return null
        val headers = HashMap<String, String>()
        while (true) {
            val line = readLine(input) ?: return null
            if (line.isEmpty()) break
            headers[line.substringBefore(':').trim().lowercase()] = line.substringAfter(':').trim()
        }
        val length = headers["content-length"]?.toInt() ?: 0
        val body = ByteArray(length)
        var read = 0
        while (read < length) {
            val n = input.read(body, read, length - read)
            if (n < 0) return null
            read += n
        }
        val query = target.substringAfter('?', "").split('&').filter { '=' in it }
            .associate { it.substringBefore('=') to URLDecoder.decode(it.substringAfter('='), Charsets.UTF_8.name()) }
        return Exchange(method, target.substringBefore('?'), query, headers, body, output, client)
    }

    private fun readLine(input: InputStream): String? {
        val line = StringBuilder()
        while (true) {
            when (val c = input.read()) {
                -1 -> return null
                '\n'.code -> return line.toString().removeSuffix("\r")
                else -> line.append(c.toChar())
            }
        }
    }

    override fun close() {
        socket.close()
        open.forEach { it.close() }
        threads.shutdownNow()
    }
}

class Exchange(
    val method: String,
    val path: String,
    val query: Map<String, String>,
    val headers: Map<String, String>,
    /** 本文そのまま（絵を受け取るとき）。 */
    val bytes: ByteArray,
    private val output: OutputStream,
    private val client: Socket,
) {
    val body: String get() = bytes.toString(Charsets.UTF_8)

    @Volatile var aborted = false
        private set

    fun respond(status: Int, body: String, extraHeaders: Map<String, String> = emptyMap()) {
        val bytes = body.toByteArray()
        output.write((head(status, extraHeaders) + "Content-Length: ${bytes.size}\r\n\r\n").toByteArray())
        output.write(bytes)
        output.flush()
    }

    /** 長さを決めずに返し始める。続けて [chunk] を呼び、最後に [endChunks]。 */
    fun beginChunks() {
        output.write((head(200, emptyMap()) + "Transfer-Encoding: chunked\r\n\r\n").toByteArray())
        output.flush()
    }

    fun chunk(text: String) {
        val bytes = text.toByteArray()
        output.write("${bytes.size.toString(16)}\r\n".toByteArray())
        output.write(bytes)
        output.write(CRLF)
        output.flush()
    }

    fun endChunks() {
        output.write("0\r\n\r\n".toByteArray())
        output.flush()
    }

    /** 応答の途中で接続を切る。 */
    fun abort() {
        aborted = true
        client.close()
    }

    private fun head(status: Int, extra: Map<String, String>): String =
        "HTTP/1.1 $status x\r\nContent-Type: application/json; charset=UTF-8\r\n" +
            extra.entries.joinToString("") { "${it.key}: ${it.value}\r\n" }

    private companion object {
        val CRLF = "\r\n".toByteArray()
    }
}
