package app.livecaster.core.companion

import app.livecaster.core.Clock
import app.livecaster.core.LiveCasterJson
import kotlinx.serialization.SerializationException
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit

/** リモコンの側の人に伝える合言葉。1台つなぐと使い終わる。 */
data class CompanionCode(val code: String, val expiresAtMs: Long)

/**
 * 配信中の端末の側（F-19）。同じ回線の [MAX_REMOTES] 台までのリモコンを受ける。
 * 作ると待ち受けを始め、[close] で全部やめる。配信の処理とは別のスレッドで動き、どの失敗もここで終わる。
 *
 * - つなげるのは、[newCode] で出した合言葉を知っている相手だけ。合言葉は [CODE_LIFE_MS] で無効になり、1度つないでも、
 *   どこからでも合わせて [MAX_WRONG] 回間違えても無効になる
 * - 合言葉を知らない相手には、様子も名前も返さない
 *
 * @throws IOException どの番号でも待ち受けられない。
 */
class CompanionHost(
    private val reaches: (InetAddress) -> Boolean,
    private val clock: Clock,
    private val listener: Listener,
    ports: List<Int> = DEFAULT_PORTS,
    private val random: SecureRandom = SecureRandom(),
) : AutoCloseable {
    /** どれも、つながりごとのスレッドから呼ばれる。 */
    interface Listener {
        fun onCommand(command: CompanionCommand)

        /** つながっているリモコンの名前。増えた・減ったときに。 */
        fun onRemotes(names: List<String>)

        /** 合言葉が使い終わった・間違いが続いて無効になった。 */
        fun onCodeGone(used: Boolean)
    }

    private class Secret(val code: CompanionCode, val salt: ByteArray, val key: ByteArray, var wrong: Int = 0)

    private inner class Remote(val name: String, val channel: CompanionChannel) {
        private val slot = ArrayBlockingQueue<ByteArray>(1)

        /** 遅いリモコンには、途中を飛ばしていちばん新しい様子だけを送る。 */
        @Synchronized
        fun offer(message: ByteArray) {
            slot.clear()
            slot.offer(message)
        }

        fun close() {
            channel.wire.close()
            // 待っていれば起こす。閉じたあとの書き込みは失敗して、そこで終わる。
            slot.offer(EMPTY)
        }

        fun write() {
            try {
                while (true) channel.send(slot.poll(CompanionChannel.ALIVE_EVERY_MS, TimeUnit.MILLISECONDS) ?: EMPTY)
            } catch (_: IOException) {
                close()
            }
        }
    }

    private val server = open(ports)
    private val lock = Any()

    // ここから下は lock の中で触る。
    private var closed = false
    private var secret: Secret? = null
    private val sockets = HashSet<Socket>()
    private val remotes = ArrayList<Remote>()
    private val tickets = HashMap<String, ByteArray>()
    private var status: ByteArray? = null

    val port: Int get() = server.localPort

    init {
        start("companion-accept", ::accept)
    }

    /** 新しい合言葉を出す。前のものは、その場で無効になる。計算が重いので、描くスレッドから呼ばない。 */
    fun newCode(): CompanionCode {
        val code = CompanionCode(CompanionCrypto.newCode(random), clock.monotonicMs() + CODE_LIFE_MS)
        val salt = bytes(CompanionCrypto.SALT_BYTES)
        val next = Secret(code, salt, CompanionCrypto.stretch(code.code, salt, CompanionCrypto.ITERATIONS))
        synchronized(lock) { secret = next }
        return code
    }

    fun dropCode() = synchronized(lock) { secret = null }

    /** つながっているリモコン全部に、いまの様子を送る。待たない。 */
    fun publish(status: CompanionStatus) {
        val message = encode(CompanionMessage.Status(status))
        val open = synchronized(lock) {
            this.status = message
            remotes.toList()
        }
        open.forEach { it.offer(message) }
    }

    /** つながっているものを全部切り、合言葉なしでつなぎ直せないようにする。 */
    fun disconnectAll() {
        val open = synchronized(lock) {
            tickets.clear()
            remotes.toList()
        }
        open.forEach { it.close() }
    }

    private fun accept() {
        while (true) {
            val socket = try {
                server.accept()
            } catch (_: IOException) {
                if (server.isClosed) return
                Thread.sleep(ACCEPT_RETRY_MS)
                continue
            }
            val admitted = reaches(socket.inetAddress) && synchronized(lock) { !closed && sockets.size < MAX_CONNECTIONS && sockets.add(socket) }
            if (admitted) start("companion-remote") { serve(socket) } else closeQuietly(socket)
        }
    }

    private fun serve(socket: Socket) {
        var remote: Remote? = null
        // 1バイトずつ送って居座る相手を、名乗る前に切る。
        val watchdog = start("companion-deadline") {
            try {
                Thread.sleep(HANDSHAKE_MS.toLong())
                closeQuietly(socket)
            } catch (_: InterruptedException) {
                // 間に合った。
            }
        }
        try {
            socket.tcpNoDelay = true
            socket.soTimeout = HANDSHAKE_MS
            val joined = greet(CompanionWire(socket)) ?: return
            watchdog.interrupt()
            remote = joined
            socket.soTimeout = CompanionChannel.SILENCE_MS
            start("companion-write", joined::write)
            while (true) accept(joined.channel.receive())
        } catch (_: IOException) {
            // 切れた・手順が合わない。どちらも、相手がつなぎ直すのを待つ。
        } finally {
            watchdog.interrupt()
            remote?.close()
            closeQuietly(socket)
            val names = synchronized(lock) {
                sockets -= socket
                if (remote != null && remotes.remove(remote)) remotes.map { it.name } else null
            }
            if (names != null) listener.onRemotes(names)
        }
    }

    private fun accept(plain: ByteArray) {
        if (plain.isEmpty()) return
        val command = try {
            LiveCasterJson.decodeFromString(CompanionCommand.serializer(), plain.decodeToString())
        } catch (_: SerializationException) {
            // 新しい版だけにある頼み。
            return
        } catch (_: IllegalArgumentException) {
            return
        }
        listener.onCommand(command)
    }

    /** 名乗りを確かめる。通ったら、様子を送る相手に加える。 */
    private fun greet(wire: CompanionWire): Remote? {
        val offered = synchronized(lock) { secret }
        val hostNonce = bytes(CompanionCrypto.NONCE_BYTES)
        // 合言葉を出していないときも、同じ形で答える。
        val salt = offered?.salt ?: bytes(CompanionCrypto.SALT_BYTES)
        wire.writeJson(CompanionHello.serializer(), CompanionHello(COMPANION_VERSION, salt.base64(), hostNonce.base64(), CompanionCrypto.ITERATIONS))
        val join = wire.readJson(CompanionJoin.serializer())
        fun refuse(reason: CompanionRefusal): Remote? {
            wire.writeJson(CompanionAnswer.serializer(), CompanionAnswer(ok = false, reason = reason))
            return null
        }
        if (join.v != COMPANION_VERSION) return refuse(CompanionRefusal.VERSION)
        val remoteNonce = join.nonce.fromBase64()
        if (remoteNonce.size != CompanionCrypto.NONCE_BYTES) throw IOException("乱数の長さが違う")
        val proof = join.proof.fromBase64()

        var codeGone: Boolean? = null
        var full = false
        val keys = synchronized(lock) {
            val key = if (join.ticket != null) tickets[join.ticket] else offered?.takeIf { it === secret && it.isValid() }?.key
            val keys = key?.let { CompanionKeys(it, hostNonce, remoteNonce) }?.takeIf { MessageDigest.isEqual(it.remoteProof, proof) }
            if (keys == null) {
                if (join.ticket == null && offered != null && offered === secret && ++offered.wrong >= MAX_WRONG) {
                    secret = null
                    codeGone = false
                }
                null
            } else if (closed || remotes.size >= MAX_REMOTES) {
                full = true
                null
            } else {
                if (join.ticket == null) {
                    secret = null
                    codeGone = true
                }
                keys
            }
        }
        codeGone?.let(listener::onCodeGone)
        if (full) return refuse(CompanionRefusal.FULL)
        if (keys == null) return refuse(if (join.ticket == null) CompanionRefusal.CODE else CompanionRefusal.TICKET)

        wire.writeJson(CompanionAnswer.serializer(), CompanionAnswer(ok = true, proof = keys.hostProof.base64()))
        val channel = CompanionChannel(wire, sendKey = keys.hostKey, receiveKey = keys.remoteKey)
        if (join.ticket == null) {
            val id = bytes(CompanionCrypto.NONCE_BYTES).base64()
            val ticket = bytes(CompanionCrypto.KEY_BYTES)
            synchronized(lock) { tickets[id] = ticket }
            channel.send(encode(CompanionMessage.Ticket(id, ticket.base64())))
        }
        val remote = Remote(join.name.filterNot(Char::isISOControl).trim().take(MAX_NAME).ifEmpty { "リモコン" }, channel)
        val names = synchronized(lock) {
            if (closed) throw IOException("もう閉じた")
            remotes += remote
            status?.let(remote::offer)
            remotes.map { it.name }
        }
        listener.onRemotes(names)
        return remote
    }

    private fun Secret.isValid() = clock.monotonicMs() < code.expiresAtMs

    private fun encode(message: CompanionMessage) = LiveCasterJson.encodeToString(CompanionMessage.serializer(), message).encodeToByteArray()

    private fun bytes(count: Int) = ByteArray(count).also(random::nextBytes)

    override fun close() {
        val (open, waiting) = synchronized(lock) {
            closed = true
            secret = null
            tickets.clear()
            remotes.toList() to sockets.toList()
        }
        try {
            server.close()
        } catch (_: IOException) {
            // 手放すだけ。
        }
        open.forEach { it.close() }
        waiting.forEach(::closeQuietly)
    }

    private fun closeQuietly(socket: Socket) {
        try {
            socket.close()
        } catch (_: IOException) {
            // 手放すだけ。
        }
    }

    private fun start(name: String, block: () -> Unit) = Thread(block, name).apply {
        isDaemon = true
        start()
    }

    companion object {
        /** 先頭が空いていれば、リモコンの側は番号を打たなくてよい。 */
        val DEFAULT_PORTS = (47_800..47_804).toList()
        const val CODE_LIFE_MS = 5 * 60_000L
        const val MAX_WRONG = 5
        const val MAX_REMOTES = 3
        private const val MAX_CONNECTIONS = 8
        private const val HANDSHAKE_MS = 5_000
        private const val ACCEPT_RETRY_MS = 1_000L
        private const val MAX_NAME = 40
        private val EMPTY = ByteArray(0)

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
