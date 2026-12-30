package app.livecaster.stream.receive

import app.livecaster.core.Clock
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.encoded.VideoFormat
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest

enum class ReceiveProblem {
    /** H.264 ではない。 */
    CODEC,

    /** 1080p より大きい。 */
    TOO_LARGE,
}

/**
 * 同じ回線の機器（アクションカメラ・別のスマートフォン・PC）から RTMP の映像を1本受ける（F-17）。
 * 作ると待ち受けを始め、[close] で全部やめる。つながっていないあいだは、接続を待つスレッドが1本眠っているだけ。
 *
 * - 受けるのは [reaches] が通す相手だけ。[key] が違う機器には、同じ相手から [MAX_WRONG_KEYS] 回で、しばらく話を聞かない
 * - 同じ合言葉で新しくつながったら、前の接続を捨てて入れ替える。電波が切れた機器が戻ったとき、古い接続の時間切れを待たせないため
 * - 名乗らずにつなぎ続ける相手が、ほかの機器の分の空きや電池を使い切れないようにする（1台から [MAX_GREETING] 本・間を空けて受ける）
 * - [Listener] は受信のスレッドから、1つずつ呼ぶ。待たせない
 *
 * @throws IOException どの番号でも待ち受けられない。
 */
class RtmpReceiver(
    private val key: String,
    private val reaches: (InetAddress) -> Boolean,
    private val clock: Clock,
    private val listener: Listener,
    ports: List<Int> = DEFAULT_PORTS,
) : AutoCloseable {
    interface Listener : EncodedFrameSink {
        fun onConnected()

        /** 切れた・相手が終えた。また同じ合言葉でつなげる。 */
        fun onDisconnected(problem: ReceiveProblem?)
    }

    private val server = open(ports)
    private val gate = KeyGate(clock)
    private val lock = Any()

    // ここから4つは lock の中で触る。
    private var closed = false
    private val connections = HashSet<Socket>()

    /** [connections] のうち、まだ合言葉を確かめていないものと、時間切れで切る見張り。 */
    private val greeting = HashMap<Socket, Thread>()
    private var publishing: Socket? = null

    /** 待ち受けている番号。 */
    val port: Int get() = server.localPort

    init {
        require(key.isNotEmpty())
        start("rtmp-accept", ::accept)
    }

    private fun accept() {
        while (true) {
            val socket = try {
                server.accept()
            } catch (_: IOException) {
                if (server.isClosed) return
                // 開けるファイルの数を使い切ったなど。空回りして電池を使わない。
                Thread.sleep(ACCEPT_RETRY_MS)
                continue
            }
            if (admit(socket)) start("rtmp-receive") { serve(socket) } else socket.closeQuietly()
            Thread.sleep(ACCEPT_GAP_MS)
        }
    }

    private fun admit(socket: Socket): Boolean {
        val address = socket.inetAddress ?: return false
        if (gate.isBlocked(address) || !reaches(address)) return false
        return synchronized(lock) {
            if (closed || connections.size >= MAX_CONNECTIONS || greeting.keys.count { it.inetAddress == address } >= MAX_GREETING) return false
            // 返事を読まずに居座る相手では、こちらの書き込みが止まる。読む側の時間切れとは別に切る。
            greeting[socket] = start("rtmp-deadline") {
                try {
                    Thread.sleep(PublisherSession.HANDSHAKE_MS)
                    socket.closeQuietly()
                } catch (_: InterruptedException) {
                    // 間に合った。
                }
            }
            connections.add(socket)
        }
    }

    /** [lock] の中で呼ぶ。 */
    private fun greeted(socket: Socket) {
        greeting.remove(socket)?.interrupt()
    }

    private fun serve(socket: Socket) {
        var problem: ReceiveProblem? = null
        try {
            val session = PublisherSession(socket, clock, authorize = { authorize(socket, it) }, sink = SinkOf(socket))
            session.run()
        } catch (e: UnsupportedMediaException) {
            problem = e.problem
        } catch (_: IOException) {
            // 切れた・手順が合わない。どちらも、相手がつなぎ直すのを待つ。
        } catch (_: RuntimeException) {
            // 外から届いたもので、アプリごと落ちて配信が終わることだけは無いようにする。
        } finally {
            socket.closeQuietly()
            synchronized(lock) {
                greeted(socket)
                connections -= socket
                if (publishing === socket) {
                    publishing = null
                    listener.onDisconnected(problem)
                }
            }
        }
    }

    private fun authorize(socket: Socket, given: String): Boolean {
        val right = MessageDigest.isEqual(given.encodeToByteArray(), key.encodeToByteArray())
        gate.onAttempt(socket.inetAddress, right)
        if (!right) return false
        synchronized(lock) {
            if (closed) return false
            greeted(socket)
            val old = publishing
            publishing = socket
            if (old != null) {
                old.closeQuietly()
                listener.onDisconnected(null)
            }
            listener.onConnected()
        }
        return true
    }

    /** 入れ替えられた古い接続の残りを、新しい映像に混ぜない。 */
    private inner class SinkOf(private val socket: Socket) : EncodedFrameSink {
        private inline fun deliver(block: Listener.() -> Unit) = synchronized(lock) {
            if (publishing === socket) listener.block()
        }

        override fun onVideoFormat(format: VideoFormat) = deliver { onVideoFormat(format) }

        override fun onAudioFormat(format: AudioFormat) = deliver { onAudioFormat(format) }

        override fun onFrame(frame: EncodedFrame) = deliver { onFrame(frame) }
    }

    override fun close() {
        val open = synchronized(lock) {
            closed = true
            if (publishing != null) {
                publishing = null
                listener.onDisconnected(null)
            }
            connections.toList()
        }
        server.closeQuietly()
        open.forEach { it.closeQuietly() }
    }

    private fun start(name: String, block: () -> Unit) = Thread(block, name).apply {
        isDaemon = true
        start()
    }

    companion object {
        /** 1935 が RTMP の決まりの番号。ほかのアプリが使っていれば次を試す。 */
        val DEFAULT_PORTS = (1935..1939).toList()

        /** 合言葉の前に付く名前。どの機器でも打ちやすいように短い決まった語にする。 */
        const val APP = "live"

        const val MAX_WRONG_KEYS = 5
        private const val MAX_CONNECTIONS = 4

        /** 合言葉を確かめる前の、1台あたりの本数。 */
        private const val MAX_GREETING = 2

        /** 続けてつながれても、ここで間が空くので、計算と電池を使わされない。 */
        private const val ACCEPT_GAP_MS = 20L
        private const val ACCEPT_RETRY_MS = 1_000L

        private fun open(ports: List<Int>): ServerSocket {
            var failure: IOException? = null
            for (port in ports) {
                try {
                    return ServerSocket(port, MAX_CONNECTIONS)
                } catch (e: IOException) {
                    failure = e
                }
            }
            throw failure ?: IOException("番号が無い")
        }
    }
}

private fun AutoCloseable.closeQuietly() {
    try {
        close()
    } catch (_: IOException) {
        // 手放すだけなので、閉じ損ねても困ることが無い。
    }
}

/** 合言葉を何度も間違える相手を、しばらく相手にしない。相手ごとに数えるので、ほかの機器の接続は止まらない。 */
internal class KeyGate(private val clock: Clock) {
    private class Record(var wrong: Int = 0, var blockedUntilMs: Long = 0)

    private val records = object : LinkedHashMap<InetAddress, Record>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<InetAddress, Record>?) = size > MAX_ADDRESSES
    }

    @Synchronized
    fun isBlocked(address: InetAddress): Boolean = (records[address]?.blockedUntilMs ?: 0) > clock.monotonicMs()

    @Synchronized
    fun onAttempt(address: InetAddress, right: Boolean) {
        if (right) {
            records.remove(address)
            return
        }
        val record = records.getOrPut(address, ::Record)
        if (++record.wrong < RtmpReceiver.MAX_WRONG_KEYS) return
        record.wrong = 0
        record.blockedUntilMs = clock.monotonicMs() + BLOCK_MS
    }

    companion object {
        const val BLOCK_MS = 60_000L
        private const val MAX_ADDRESSES = 64
    }
}
