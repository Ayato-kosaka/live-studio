package app.livecaster.stream.e2e

import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.KeyStore
import java.util.concurrent.CopyOnWriteArrayList
import javax.net.ServerSocketFactory
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory
import kotlin.concurrent.thread

/** 送る側と受信サーバーの間に立つ中継。回線を細くする・黙って止める・切る。[tls] を渡すと、暗号化をここで受け持つ。 */
internal class Relay(private val upstreamPort: Int, tls: SSLContext? = null) : AutoCloseable {
    /** 1秒に通す量。0 なら黙って止まる（切れたとは知らせない）。 */
    @Volatile var bytesPerSecond = Long.MAX_VALUE

    private val sockets = CopyOnWriteArrayList<Socket>()
    private val factory = tls?.serverSocketFactory ?: ServerSocketFactory.getDefault()
    private val server: ServerSocket = factory.createServerSocket().apply {
        // 中継の側に溜まると、送る側から細さが見えない。
        receiveBufferSize = 16 * 1024
        bind(java.net.InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0))
    }
    val port = server.localPort

    @Volatile var accepted = 0
        private set

    init {
        thread(isDaemon = true) {
            while (!server.isClosed) {
                val client = try {
                    server.accept()
                } catch (_: IOException) {
                    break
                }
                accepted++
                sockets += client
                thread(isDaemon = true) { serve(client) }
            }
        }
    }

    private fun serve(client: Socket) {
        try {
            // 暗号化の握手に失敗したら、受信サーバーにはつながない（1本しか受けないため）。
            if (client is javax.net.ssl.SSLSocket) client.startHandshake()
            Socket("127.0.0.1", upstreamPort).use { upstream ->
                sockets += upstream
                val back = thread(isDaemon = true) { copy(upstream, client, limited = false) }
                copy(client, upstream, limited = true)
                upstream.shutdownOutput()
                back.join()
            }
        } catch (_: IOException) {
            // 切るのもこの中継の仕事。
        } finally {
            client.closeQuietly()
        }
    }

    private fun copy(from: Socket, to: Socket, limited: Boolean) {
        try {
            val buffer = ByteArray(4096)
            while (true) {
                while (limited && bytesPerSecond == 0L) Thread.sleep(10)
                val read = from.getInputStream().read(buffer)
                if (read < 0) return
                to.getOutputStream().write(buffer, 0, read)
                val rate = bytesPerSecond
                if (limited && rate in 1 until 100_000_000) Thread.sleep(read * 1_000L / rate, 0)
            }
        } catch (_: IOException) {
            // 切れたら終わる。
        }
    }

    fun cut() {
        sockets.forEach { it.closeQuietly() }
        sockets.clear()
    }

    override fun close() {
        server.close()
        cut()
    }
}

private fun Socket.closeQuietly() {
    try {
        close()
    } catch (_: IOException) {
        // 手放すだけ。
    }
}

/** 試験だけの証明書。作るたびに変わり、どこにも残さない。 */
internal class TestCertificate(directory: File, name: String) {
    private val password = "changeit".toCharArray()
    private val store: KeyStore

    init {
        val file = File(directory, "${System.nanoTime()}.p12")
        Ffmpeg.run(
            File(System.getProperty("java.home"), "bin/keytool").path,
            "-genkeypair", "-alias", "test", "-keyalg", "EC", "-dname", "CN=$name", "-ext", "san=dns:$name",
            "-validity", "2", "-storetype", "PKCS12", "-keystore", file.path, "-storepass", String(password),
        )
        store = KeyStore.getInstance(file, password)
    }

    val server: SSLContext = SSLContext.getInstance("TLS").apply {
        val keys = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm())
        keys.init(store, password)
        init(keys.keyManagers, null, null)
    }

    /** この証明書だけを信じる側。 */
    val client: SSLContext = SSLContext.getInstance("TLS").apply {
        val trusted = KeyStore.getInstance(KeyStore.getDefaultType()).apply {
            load(null)
            setCertificateEntry("test", store.getCertificate("test"))
        }
        val trust = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
        trust.init(trusted)
        init(null, trust.trustManagers, null)
    }
}
