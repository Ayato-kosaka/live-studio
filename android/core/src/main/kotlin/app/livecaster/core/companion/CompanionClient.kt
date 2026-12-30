package app.livecaster.core.companion

import app.livecaster.core.LiveCasterJson
import kotlinx.serialization.SerializationException
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/** つなぐための、合言葉か札のどちらか。 */
sealed interface CompanionCredential {
    class Code(val code: String) : CompanionCredential {
        override fun toString() = "Code"
    }

    class Ticket(val ticket: CompanionTicket) : CompanionCredential
}

/** つながらなかった・切れた理由。 */
sealed interface CompanionEnd {
    data class Refused(val reason: CompanionRefusal) : CompanionEnd

    /** 届かない・途中で切れた。札があれば、そのままつなぎ直せる。 */
    data object Lost : CompanionEnd

    /** 相手が合言葉を知らないまま答えた。別の端末か、なりすまし。 */
    data object Impostor : CompanionEnd
}

/**
 * リモコンの側（F-19）。作るとつなぎに行き、切れるか [close] で終わる。つなぎ直すときは新しく作る。
 * [Listener] は中のスレッドから呼ばれ、[Listener.onEnd] のあとには何も届かない。[close] では [Listener.onEnd] を呼ばない。
 */
class CompanionClient(
    private val host: String,
    private val port: Int,
    private val credential: CompanionCredential,
    private val name: String,
    private val listener: Listener,
    /** 端末に回線が2つあるとき、同じ回線の方でつなぐためのもの。 */
    newSocket: () -> Socket = ::Socket,
    private val random: SecureRandom = SecureRandom(),
) : AutoCloseable {
    interface Listener {
        /** 合言葉でつないだときに1度だけ。 */
        fun onTicket(ticket: CompanionTicket)

        fun onStatus(status: CompanionStatus)

        fun onEnd(end: CompanionEnd)
    }

    private val socket = newSocket()
    private val outbox = LinkedBlockingQueue<ByteArray>(MAX_WAITING)

    @Volatile
    private var closed = false

    @Volatile
    private var ready = false

    private val reader = Thread(::run, "companion-client").apply {
        isDaemon = true
        start()
    }

    /** 送れたら true。つながっていないあいだに押した分は、あとから効くと困るので溜めない。 */
    fun send(command: CompanionCommand): Boolean =
        ready && outbox.offer(LiveCasterJson.encodeToString(CompanionCommand.serializer(), command).encodeToByteArray())

    private fun run() {
        var writer: Thread? = null
        val end = try {
            socket.connect(InetSocketAddress(host, port), CONNECT_MS)
            socket.tcpNoDelay = true
            socket.soTimeout = HANDSHAKE_MS
            val channel = join(CompanionWire(socket))
            socket.soTimeout = CompanionChannel.SILENCE_MS
            ready = true
            writer = Thread({ write(channel) }, "companion-client-write").apply {
                isDaemon = true
                start()
            }
            listen(channel)
        } catch (e: Ended) {
            e.end
        } catch (_: IOException) {
            CompanionEnd.Lost
        } catch (_: IllegalArgumentException) {
            // 番号や名前として正しくない宛先。
            CompanionEnd.Lost
        }
        ready = false
        writer?.interrupt()
        closeSocket()
        if (!closed) listener.onEnd(end)
    }

    private class Ended(val end: CompanionEnd) : IOException()

    private fun join(wire: CompanionWire): CompanionChannel {
        val hello = wire.readJson(CompanionHello.serializer())
        if (hello.v != COMPANION_VERSION) throw Ended(CompanionEnd.Refused(CompanionRefusal.VERSION))
        // 相手の言うとおりの回数を計算すると、いくらでも待たされる。少なすぎる回数は、なりすました相手が、こちらの証明から
        // 合言葉を総当たりで当てるためのもの（1回なら、合言葉の期限のうちに当たる）。
        if (hello.iterations !in CompanionCrypto.ITERATIONS..CompanionCrypto.ITERATIONS * 10) throw IOException("回数が正しくない")
        val nonce = ByteArray(CompanionCrypto.NONCE_BYTES).also(random::nextBytes)
        val secret = when (credential) {
            is CompanionCredential.Code -> CompanionCrypto.stretch(credential.code, hello.salt.fromBase64(), hello.iterations)
            is CompanionCredential.Ticket -> credential.ticket.secret
        }
        val keys = CompanionKeys(secret, hello.nonce.fromBase64(), nonce)
        val ticket = (credential as? CompanionCredential.Ticket)?.ticket?.id
        wire.writeJson(CompanionJoin.serializer(), CompanionJoin(COMPANION_VERSION, nonce.base64(), keys.remoteProof.base64(), name, ticket))
        val answer = wire.readJson(CompanionAnswer.serializer())
        if (!answer.ok) throw Ended(CompanionEnd.Refused(answer.reason ?: CompanionRefusal.CODE))
        if (!MessageDigest.isEqual(answer.proof?.fromBase64(), keys.hostProof)) throw Ended(CompanionEnd.Impostor)
        return CompanionChannel(wire, sendKey = keys.remoteKey, receiveKey = keys.hostKey)
    }

    private fun listen(channel: CompanionChannel): Nothing {
        while (true) receive(channel.receive())
    }

    private fun receive(plain: ByteArray) {
        if (plain.isEmpty()) return
        val message = try {
            LiveCasterJson.decodeFromString(CompanionMessage.serializer(), plain.decodeToString())
        } catch (_: SerializationException) {
            return
        } catch (_: IllegalArgumentException) {
            return
        }
        if (closed) return
        when (message) {
            is CompanionMessage.Ticket -> listener.onTicket(CompanionTicket(message.id, message.secret.fromBase64()))
            is CompanionMessage.Status -> listener.onStatus(message.status)
        }
    }

    private fun write(channel: CompanionChannel) {
        try {
            while (true) channel.send(outbox.poll(CompanionChannel.ALIVE_EVERY_MS, TimeUnit.MILLISECONDS) ?: ByteArray(0))
        } catch (_: InterruptedException) {
            // 終わり。
        } catch (_: IOException) {
            // 読む側にも同じ知らせが届く。
            closeSocket()
        }
    }

    private fun closeSocket() {
        try {
            socket.close()
        } catch (_: IOException) {
            // 手放すだけ。
        }
    }

    override fun close() {
        closed = true
        closeSocket()
        reader.interrupt()
    }

    companion object {
        private const val CONNECT_MS = 5_000

        /** 相手の計算の分だけ、長めに待つ。 */
        private const val HANDSHAKE_MS = 10_000
        private const val MAX_WAITING = 32

        /** 打ち込まれた合言葉を、そろった形にする。合言葉の形でなければ null。 */
        fun normalizeCode(input: String): String? = CompanionCrypto.normalizeCode(input)

        /** 「192.168.1.20」か「192.168.1.20:47801」。読めなければ null。 */
        fun parseAddress(input: String): Pair<String, Int>? {
            val text = input.trim()
            val match = ADDRESS.matchEntire(text) ?: return null
            if (match.groupValues.slice(1..4).any { it.toInt() > 255 }) return null
            val port = match.groupValues[5].ifEmpty { CompanionHost.DEFAULT_PORTS.first().toString() }.toInt()
            return if (port in 1..65_535) text.substringBefore(':') to port else null
        }

        private val ADDRESS = Regex("""(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?::(\d{1,5}))?""")
    }
}
