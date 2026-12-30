package app.livecaster.stream.rtmp

import java.io.EOFException
import java.io.InputStream

internal object MessageType {
    const val SET_CHUNK_SIZE = 1
    const val ABORT = 2
    const val ACKNOWLEDGEMENT = 3
    const val USER_CONTROL = 4
    const val WINDOW_ACK_SIZE = 5
    const val SET_PEER_BANDWIDTH = 6
    const val AUDIO = 8
    const val VIDEO = 9
    const val DATA = 18
    const val COMMAND_AMF3 = 17
    const val COMMAND = 20
}

/** チャンクの流れの番号。種類ごとに分けると、時刻を前との差だけで書ける。 */
internal object ChunkStream {
    const val CONTROL = 2
    const val COMMAND = 3
    const val AUDIO = 4
    const val VIDEO = 6
}

/** [timestampMs] は相手の時計。始まりの値に意味は無い。 */
internal class RtmpMessage(val type: Int, val payload: ByteArray, val timestampMs: Long = 0)

private const val EXTENDED = 0xFFFFFF
private const val DEFAULT_CHUNK_SIZE = 128

/** メッセージをチャンクに切って [out] に足す。1本の接続に1つ。 */
internal class ChunkWriter(private val out: ByteSink) {
    var chunkSize = DEFAULT_CHUNK_SIZE

    private val lastTimestamp = HashMap<Int, Long>()

    /** [timestampMs] は接続をまたいで続く時刻。4時間39分を過ぎると24ビットに入らないので、拡張の欄に書く。 */
    fun message(chunkStream: Int, type: Int, streamId: Int, timestampMs: Long, payload: ByteArray, length: Int) {
        val previous = lastTimestamp.put(chunkStream, timestampMs)
        // 同じ流れの2つ目からは、流れの番号を省いて差だけを書く。戻った時刻は差で書けないので全部書く。
        val useDelta = previous != null && timestampMs >= previous && chunkStream != ChunkStream.CONTROL
        val time = if (useDelta) timestampMs - previous else timestampMs and 0xFFFF_FFFFL
        val extended = time >= EXTENDED

        out.u8((if (useDelta) 1 shl 6 else 0) or chunkStream)
        out.u24(if (extended) EXTENDED else time.toInt())
        out.u24(length)
        out.u8(type)
        if (!useDelta) out.u32LittleEndian(streamId.toLong())
        if (extended) out.u32(time)

        var at = 0
        while (true) {
            val end = minOf(at + chunkSize, length)
            out.bytes(payload, at, end)
            at = end
            if (at == length) return
            out.u8((3 shl 6) or chunkStream)
            if (extended) out.u32(time)
        }
    }
}

/**
 * 相手からのチャンクをメッセージに戻す。[onBytes] に読んだ量を知らせる（受け取りの返事に要る）。
 * [maxMessage] は、壊れた長さでメモリを取らされないための上限。配信のサーバーからは大きなものは来ない。
 */
internal class ChunkReader(
    private val input: InputStream,
    var maxMessage: Int = 1 shl 20,
    private val onBytes: (Int) -> Unit = {},
) {
    private class Stream {
        var timestampMs = 0L
        var deltaMs = 0L
        var length = 0
        var type = 0
        var extended = false
        var payload: ByteArray? = null
        var filled = 0
    }

    private var chunkSize = DEFAULT_CHUNK_SIZE
    private val streams = HashMap<Int, Stream>()

    /** 1つ読み終わるまで待つ。閉じられたら [EOFException]。 */
    fun next(): RtmpMessage {
        while (true) {
            val message = chunk() ?: continue
            when (message.type) {
                MessageType.SET_CHUNK_SIZE -> {
                    val size = message.uint32()
                    // メッセージより大きくてもよい。まとめて送る機器は、とても大きな値を言う。場所は [maxMessage] までしか取らない。
                    if (size !in 1..Int.MAX_VALUE) throw ProtocolException("chunk-size")
                    chunkSize = size.toInt()
                }
                MessageType.ABORT -> streams[message.uint32().toInt()]?.payload = null
                else -> return message
            }
        }
    }

    private fun chunk(): RtmpMessage? {
        val head = u8()
        val format = head ushr 6
        val id = when (val short = head and 0x3F) {
            0 -> 64 + u8()
            1 -> 64 + u8() + (u8() shl 8)
            else -> short
        }
        val stream = streams[id] ?: run {
            if (format == 3) throw ProtocolException("chunk-header")
            if (streams.size >= MAX_STREAMS) throw ProtocolException("chunk-streams")
            Stream().also { streams[id] = it }
        }
        var time = 0L
        if (format <= 2) {
            time = u24().toLong()
            stream.extended = time == EXTENDED.toLong()
        }
        if (format <= 1) {
            stream.length = u24()
            stream.type = u8()
            if (stream.length > maxMessage) throw ProtocolException("message-size")
            stream.payload = null
        }
        if (format == 0) repeat(4) { u8() }
        if (stream.extended) time = (u24().toLong() shl 8) or u8().toLong()

        val payload = stream.payload ?: ByteArray(stream.length).also {
            stream.payload = it
            stream.filled = 0
            stream.advance(format, time)
        }
        val count = minOf(chunkSize, payload.size - stream.filled)
        readFully(payload, stream.filled, count)
        stream.filled += count
        if (stream.filled < payload.size) return null
        stream.payload = null
        return RtmpMessage(stream.type, payload, stream.timestampMs)
    }

    /** 時刻を全部書いたチャンクの次に、時刻を省いて続ける送り手がある（librtmp）。同じ時刻という意味なので、差は 0 から始める。 */
    private fun Stream.advance(format: Int, time: Long) {
        when (format) {
            0 -> {
                timestampMs = time
                deltaMs = 0
            }
            1, 2 -> deltaMs = time
        }
        timestampMs += deltaMs
    }

    private fun u8(): Int {
        val value = input.read()
        if (value < 0) throw EOFException("相手が閉じた")
        onBytes(1)
        return value
    }

    private fun u24(): Int = (u8() shl 16) or (u8() shl 8) or u8()

    private fun readFully(target: ByteArray, from: Int, count: Int) {
        var at = from
        while (at < from + count) {
            val read = input.read(target, at, from + count - at)
            if (read < 0) throw EOFException("相手が閉じた")
            at += read
        }
        onBytes(count)
    }

    private companion object {
        const val MAX_STREAMS = 64
    }
}

internal fun RtmpMessage.uint32(from: Int = 0): Long {
    if (payload.size < from + 4) throw ProtocolException("control-size")
    return (0 until 4).fold(0L) { sum, i -> (sum shl 8) or (payload[from + i].toLong() and 0xFF) }
}
