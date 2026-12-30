package app.livecaster.stream.receive

import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrame.Kind
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.stream.rtmp.ByteSink
import app.livecaster.stream.rtmp.SpsBits

/** 受け取れない映像。 */
internal class UnsupportedMediaException(val problem: ReceiveProblem) : Exception(problem.name)

/**
 * RTMP の映像と音の中身を、アプリの中の形（H.264 は Annex B・AAC はそのまま）に戻す。
 * 届いたものは信用せず、長さを確かめる。読めない1コマは捨てて続ける。
 */
internal class IncomingMedia(private val sink: EncodedFrameSink) {
    private var baseMs: Long? = null
    private var nalLengthBytes = 0
    private var hasAudio = false
    private var declaredFps = DEFAULT_FPS
    private var declaredKbps = DEFAULT_KBPS

    /** 送り手の申告。無くても受けられる。 */
    fun metadata(values: Map<*, *>) {
        declaredFps = (values["framerate"] as? Double)?.toInt()?.takeIf { it in 1..240 } ?: DEFAULT_FPS
        declaredKbps = (values["videodatarate"] as? Double)?.toInt()?.takeIf { it in 1..200_000 } ?: DEFAULT_KBPS
    }

    fun video(data: ByteArray, timestampMs: Long) {
        if (data.isEmpty()) return
        val head = data[0].toInt() and 0xFF
        // 上の1ビットが立っているのは、方式を4文字で書く新しい形（HEVC・AV1）。
        if (head and 0x80 != 0 || head and 0x0F != AVC) throw UnsupportedMediaException(ReceiveProblem.CODEC)
        if (data.size < 5) return
        when (data[1].toInt()) {
            0 -> sink.onVideoFormat(avcConfiguration(data))
            1 -> {
                if (nalLengthBytes == 0) return
                val picture = annexB(data, 5) ?: return
                val offsetMs = ((data[2].toInt() shl 16) or (data.u8(3) shl 8) or data.u8(4)).toLong()
                sink.onFrame(EncodedFrame(Kind.VIDEO, picture, timeUs(timestampMs + offsetMs), (head shr 4) == KEY, timeUs(timestampMs)))
            }
        }
    }

    fun audio(data: ByteArray, timestampMs: Long) {
        // AAC でない音は捨てて、映像だけを使う。
        if (data.size < 3 || (data.u8(0) shr 4) != AAC) return
        val body = data.copyOfRange(2, data.size)
        if (data[1].toInt() == 0) {
            val format = audioFormat(body)
            hasAudio = format != null
            if (format != null) sink.onAudioFormat(format)
        } else if (hasAudio) {
            sink.onFrame(EncodedFrame(Kind.AUDIO, body, timeUs(timestampMs), true))
        }
    }

    private fun timeUs(timestampMs: Long): Long {
        val base = baseMs ?: timestampMs.also { baseMs = it }
        return (timestampMs - base).coerceAtLeast(0) * 1_000
    }

    /** AVCDecoderConfigurationRecord（ISO/IEC 14496-15）。使うのは最初の SPS と PPS。 */
    private fun avcConfiguration(data: ByteArray): VideoFormat = try {
        val lengthBytes = (data[9].toInt() and 3) + 1
        require(lengthBytes != 3 && data[10].toInt() and 0x1F > 0)
        val spsEnd = 13 + data.u16(11)
        val sps = data.copyOfRange(13, spsEnd)
        require(data[spsEnd] > 0)
        val pps = data.copyOfRange(spsEnd + 3, spsEnd + 3 + data.u16(spsEnd + 1))
        // 終わりが無いと、後ろに 0 が足された嘘の PPS になる。
        require(spsEnd + 3 + pps.size <= data.size)
        val (width, height) = SpsSize.of(sps)
        if (maxOf(width, height) > MAX_LONG_SIDE || minOf(width, height) > MAX_SHORT_SIDE) {
            throw UnsupportedMediaException(ReceiveProblem.TOO_LARGE)
        }
        nalLengthBytes = lengthBytes
        VideoFormat(width, height, declaredFps, declaredKbps, sps, pps)
    } catch (_: IndexOutOfBoundsException) {
        throw UnsupportedMediaException(ReceiveProblem.CODEC)
    } catch (_: IllegalArgumentException) {
        throw UnsupportedMediaException(ReceiveProblem.CODEC)
    }

    /** 長さで区切った NAL を、開始符号で区切る形に直す。形（SPS・PPS）と区切りの印は [VideoFormat] で渡すので外す。 */
    private fun annexB(data: ByteArray, from: Int): ByteArray? {
        val out = ByteSink(data.size + 16)
        var at = from
        while (at + nalLengthBytes <= data.size) {
            var length = 0L
            repeat(nalLengthBytes) { length = (length shl 8) or data.u8(at++).toLong() }
            if (length > data.size - at) return null
            val end = at + length.toInt()
            if (length > 0 && data[at].toInt() and 0x1F !in 7..9) out.u32(1).bytes(data, at, end)
            at = end
        }
        return if (out.size == 0) null else out.toByteArray()
    }

    /** AudioSpecificConfig（ISO/IEC 14496-3）。AAC-LC と、それを土台にした HE-AAC だけ。 */
    private fun audioFormat(asc: ByteArray): AudioFormat? {
        if (asc.size < 2) return null
        val type = asc.u8(0) shr 3
        val index = ((asc.u8(0) and 7) shl 1) or (asc.u8(1) shr 7)
        val channels = (asc.u8(1) shr 3) and 0x0F
        val rate = SAMPLE_RATES.getOrNull(index) ?: return null
        if (type !in AAC_TYPES || channels !in 1..2) return null
        return AudioFormat(rate, channels, asc = asc)
    }

    private companion object {
        const val KEY = 1
        const val AVC = 7
        const val AAC = 10
        const val DEFAULT_FPS = 30
        const val DEFAULT_KBPS = 4_000
        const val MAX_LONG_SIDE = 1_920
        const val MAX_SHORT_SIDE = 1_088
        val AAC_TYPES = setOf(2, 5, 29)
        val SAMPLE_RATES = listOf(96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000)
    }
}

private fun ByteArray.u8(at: Int): Int = this[at].toInt() and 0xFF

private fun ByteArray.u16(at: Int): Int = (u8(at) shl 8) or u8(at + 1)

/** H.264 の SPS から、切り抜いたあとの絵の大きさを読む。読めなければ [IllegalArgumentException]。 */
internal object SpsSize {
    private val WITH_CHROMA = setOf(100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135)

    fun of(sps: ByteArray): Pair<Int, Int> {
        require(sps.size >= 5)
        val bits = SpsBits(sps, skipBytes = 4)
        bits.ue()
        var chroma = 1
        if (sps[1].toInt() and 0xFF in WITH_CHROMA) {
            chroma = bits.ue()
            require(chroma in 0..3)
            if (chroma == 3) bits.skip(1)
            repeat(2) { bits.ue() }
            bits.skip(1)
            if (bits.bits(1) == 1) repeat(if (chroma == 3) 12 else 8) { i -> if (bits.bits(1) == 1) scalingList(bits, if (i < 6) 16 else 64) }
        }
        bits.ue()
        when (bits.ue()) {
            0 -> bits.ue()
            1 -> {
                bits.skip(1)
                repeat(2) { bits.se() }
                val count = bits.ue()
                require(count in 0..255)
                repeat(count) { bits.se() }
            }
        }
        bits.ue()
        bits.skip(1)
        val widthBlocks = bits.ue() + 1
        val heightUnits = bits.ue() + 1
        require(widthBlocks in 1..1_024 && heightUnits in 1..1_024)
        val frameOnly = bits.bits(1)
        if (frameOnly == 0) bits.skip(1)
        bits.skip(1)
        val crop = if (bits.bits(1) == 1) List(4) { bits.ue() } else List(4) { 0 }
        require(crop.all { it in 0..4_096 })
        val cropX = if (chroma == 1 || chroma == 2) 2 else 1
        val cropY = (if (chroma == 1) 2 else 1) * (2 - frameOnly)
        val width = widthBlocks * 16 - (crop[0] + crop[1]) * cropX
        val height = heightUnits * 16 * (2 - frameOnly) - (crop[2] + crop[3]) * cropY
        require(width > 0 && height > 0)
        return width to height
    }

    private fun scalingList(bits: SpsBits, size: Int) {
        var last = 8
        var next = 8
        repeat(size) {
            if (next != 0) next = (last + bits.se() + 256) % 256
            if (next != 0) last = next
        }
    }
}
