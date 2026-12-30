package app.livecaster.core.companion

import app.livecaster.core.LiveCasterJson
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import java.io.DataInputStream
import java.io.IOException
import java.net.Socket
import java.security.GeneralSecurityException
import java.util.Base64

/** 配信中の端末が、つながった相手に最初に送る。ここに合言葉の手がかりは無い。 */
@Serializable
internal data class CompanionHello(val v: Int, val salt: String, val nonce: String, val iterations: Int)

/** リモコンの返事。[ticket] があれば、合言葉ではなく前に受け取った札でつなぐ。 */
@Serializable
internal data class CompanionJoin(val v: Int, val nonce: String, val proof: String, val name: String, val ticket: String? = null)

@Serializable
internal data class CompanionAnswer(val ok: Boolean, val proof: String? = null, val reason: CompanionRefusal? = null)

/** 断った理由。リモコンの画面が、次の一手に直す。 */
@Serializable
enum class CompanionRefusal {
    /** 合言葉が違う・期限が切れた・もう使われた。どれかは教えない。 */
    CODE,

    /** 札が無効になった。合言葉でつなぎ直す。 */
    TICKET,

    /** つなげる台数がいっぱい。 */
    FULL,

    /** 手順の版が違う。どちらかのアプリが古い。 */
    VERSION,
}

/** つながったあとに、配信中の端末から送るもの。 */
@Serializable
internal sealed interface CompanionMessage {
    /** 電波が切れたときに、合言葉なしでつなぎ直すための札。配信中の端末がリモコンをやめるまで使える。 */
    @Serializable
    @SerialName("ticket")
    data class Ticket(val id: String, val secret: String) : CompanionMessage

    @Serializable
    @SerialName("status")
    data class Status(val status: CompanionStatus) : CompanionMessage
}

/** 前につないだ相手に、合言葉なしでつなぎ直すための札。端末には保存しない。 */
class CompanionTicket internal constructor(internal val id: String, internal val secret: ByteArray) {
    override fun toString() = "CompanionTicket"
}

internal const val COMPANION_VERSION = 1

/** 長さ（4バイト・大きい桁から）を頭に付けて送り合う。書くのも読むのも、それぞれ1つのスレッドから。 */
internal class CompanionWire(private val socket: Socket) {
    private val input = DataInputStream(socket.getInputStream().buffered())
    private val output = socket.getOutputStream()

    fun write(body: ByteArray) {
        require(body.size <= MAX_BODY)
        val frame = ByteArray(4 + body.size)
        for (i in 0 until 4) frame[i] = (body.size shr (24 - 8 * i)).toByte()
        body.copyInto(frame, 4)
        output.write(frame)
        output.flush()
    }

    /** @throws IOException 切れた・時間切れ・大きすぎる。 */
    fun read(limit: Int = MAX_BODY): ByteArray {
        val size = input.readInt()
        if (size !in 0..limit) throw IOException("大きさが正しくない")
        return ByteArray(size).also(input::readFully)
    }

    fun <T> writeJson(serializer: KSerializer<T>, value: T) = write(LiveCasterJson.encodeToString(serializer, value).encodeToByteArray())

    fun <T> readJson(serializer: KSerializer<T>): T = try {
        LiveCasterJson.decodeFromString(serializer, read(MAX_HANDSHAKE).decodeToString())
    } catch (e: SerializationException) {
        throw IOException("読めない", e)
    } catch (e: IllegalArgumentException) {
        throw IOException("読めない", e)
    }

    fun close() {
        try {
            socket.close()
        } catch (_: IOException) {
            // 手放すだけ。
        }
    }

    companion object {
        const val MAX_BODY = 64 * 1024
        const val MAX_HANDSHAKE = 2 * 1024
    }
}

/** 証明が済んだあとの、暗号の中のやり取り。空の中身は、生きていることの知らせ。 */
internal class CompanionChannel(val wire: CompanionWire, sendKey: ByteArray, receiveKey: ByteArray) {
    private val sealing = CompanionCipher(sendKey)
    private val opening = CompanionCipher(receiveKey)

    fun send(plain: ByteArray) = wire.write(sealing.seal(plain))

    fun receive(): ByteArray = try {
        opening.open(wire.read())
    } catch (e: GeneralSecurityException) {
        throw IOException("暗号が合わない", e)
    }

    companion object {
        const val ALIVE_EVERY_MS = 5_000L

        /** これだけ何も届かなければ、切れたとみなす。 */
        const val SILENCE_MS = 15_000
    }
}

internal fun ByteArray.base64(): String = Base64.getEncoder().encodeToString(this)

internal fun String.fromBase64(): ByteArray = try {
    Base64.getDecoder().decode(this)
} catch (e: IllegalArgumentException) {
    throw IOException("読めない", e)
}
