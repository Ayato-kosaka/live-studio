package app.livecaster.stream.rtmp

import app.livecaster.core.encoded.VideoCodec

internal object Nal {
    /** 開始符号から始まっているか。始まっていないものは中身の区切りが分からず、送ると受け手の絵が崩れる。 */
    fun isAnnexB(data: ByteArray): Boolean = startCodeLength(data, 0) > 0

    /**
     * Annex B の NAL を順に [each] に渡す（始まりと終わりの位置）。
     * SPS・PPS・VPS と区切りの印は、形として別に送る決まりなので飛ばす。
     */
    inline fun forEachPicture(data: ByteArray, codec: VideoCodec, each: (from: Int, to: Int) -> Unit) {
        var start = nextStartCode(data, 0)
        while (start < data.size) {
            val from = start + startCodeLength(data, start)
            val next = nextStartCode(data, from)
            var to = next
            // NAL の最後は必ず 0 以外。後ろに付いた詰め物の 0 は中身ではない。
            while (to > from && data[to - 1].toInt() == 0) to--
            if (to > from && !isConfiguration(data[from].toInt(), codec)) each(from, to)
            start = next
        }
    }

    fun isConfiguration(header: Int, codec: VideoCodec): Boolean = when (codec) {
        VideoCodec.H264 -> (header and 0x1F) in 7..9
        VideoCodec.HEVC -> ((header ushr 1) and 0x3F) in 32..35
    }

    fun startCodeLength(data: ByteArray, at: Int): Int = when {
        at + 3 > data.size || data[at].toInt() != 0 || data[at + 1].toInt() != 0 -> 0
        data[at + 2].toInt() == 1 -> 3
        at + 4 <= data.size && data[at + 2].toInt() == 0 && data[at + 3].toInt() == 1 -> 4
        else -> 0
    }

    fun nextStartCode(data: ByteArray, from: Int): Int {
        var at = from
        while (at + 3 <= data.size) {
            // 3つ目が 1 より大きければ、そこまでのどこからも開始符号は始まらない。
            val third = data[at + 2].toInt()
            if (third !in 0..1) {
                at += 3
            } else if (startCodeLength(data, at) > 0) {
                return at
            } else {
                at++
            }
        }
        return data.size
    }
}

/** SPS の先頭の数項目だけを読む。偽の開始符号を避けるために挟まれた 03 を外してから読む。 */
internal class SpsBits(nal: ByteArray, skipBytes: Int) {
    private val data = ByteSink(nal.size).apply {
        var zeros = 0
        for (i in skipBytes until nal.size) {
            val value = nal[i].toInt()
            if (zeros >= 2 && value == 3) {
                zeros = 0
                continue
            }
            zeros = if (value == 0) zeros + 1 else 0
            u8(value)
        }
    }.toByteArray()
    private var at = 0

    fun bits(count: Int): Int {
        var value = 0
        repeat(count) { value = (value shl 1) or bit() }
        return value
    }

    fun skip(count: Int) {
        at += count
    }

    /** 指数ゴロム符号。 */
    fun ue(): Int {
        var zeros = 0
        while (bit() == 0) if (++zeros > 31) throw IllegalArgumentException("SPS が読めない")
        return (1 shl zeros) - 1 + bits(zeros)
    }

    /** 符号つきの指数ゴロム符号。 */
    fun se(): Int = ue().let { if (it % 2 == 0) -(it / 2) else it / 2 + 1 }

    private fun bit(): Int {
        require(at < data.size * 8) { "SPS が短い" }
        return ((data[at / 8].toInt() ushr (7 - at % 8)) and 1).also { at++ }
    }
}
