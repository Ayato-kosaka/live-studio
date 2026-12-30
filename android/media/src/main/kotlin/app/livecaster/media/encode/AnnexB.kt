package app.livecaster.media.encode

import app.livecaster.core.encoded.VideoCodec

/** H.264 と HEVC の Annex B（開始符号区切り）の読み書き。 */
internal object AnnexB {
    private enum class Kind { VPS, SPS, PPS, DELIMITER, PICTURE }

    /** [vps] は HEVC だけにある。 */
    class ParameterSets(val sps: ByteArray, val pps: ByteArray, val vps: ByteArray? = null) {
        fun sameAs(other: ParameterSets): Boolean =
            sps.contentEquals(other.sps) && pps.contentEquals(other.pps) && vps.contentEquals(other.vps)
    }

    /** 符号化器の `csd-0` などから、復号の設定を取り出す。機種により1つにまとまっていることも、前後に別の NAL があることもある。 */
    fun parameterSets(codec: VideoCodec, vararg csd: ByteArray?): ParameterSets? {
        val found = HashMap<Kind, ByteArray>()
        for (data in csd) {
            if (data == null) continue
            forEachNal(data) { start, end ->
                val kind = kind(codec, data[start])
                if (kind !in found) found[kind] = data.copyOfRange(start, end)
            }
        }
        val vps = found[Kind.VPS]
        if (codec == VideoCodec.HEVC && vps == null) return null
        return ParameterSets(found[Kind.SPS] ?: return null, found[Kind.PPS] ?: return null, vps)
    }

    private fun kind(codec: VideoCodec, header: Byte): Kind = when (codec) {
        VideoCodec.H264 -> when (header.toInt() and 0x1f) {
            7 -> Kind.SPS
            8 -> Kind.PPS
            9 -> Kind.DELIMITER
            else -> Kind.PICTURE
        }
        VideoCodec.HEVC -> when ((header.toInt() ushr 1) and 0x3f) {
            32 -> Kind.VPS
            33 -> Kind.SPS
            34 -> Kind.PPS
            35 -> Kind.DELIMITER
            else -> Kind.PICTURE
        }
    }

    /**
     * 1画面ぶんを、約束の形（VPS・SPS・PPS なし、4バイトの開始符号）にそろえる。画の中身が無ければ null。
     * ほとんどの機種では初めからその形なので、そのときは複製しない。
     */
    fun normalize(codec: VideoCodec, data: ByteArray): ByteArray? {
        var size = 0
        var count = 0
        var clean = true
        forEachNal(data) { start, end ->
            if (kind(codec, data[start]) != Kind.PICTURE) {
                clean = false
            } else {
                size += 4 + end - start
                count++
            }
        }
        if (count == 0) return null
        if (clean && size == data.size) return data
        val out = ByteArray(size)
        var at = 0
        forEachNal(data) { start, end ->
            if (kind(codec, data[start]) == Kind.PICTURE) {
                out[at + 3] = 1
                data.copyInto(out, at + 4, start, end)
                at += 4 + end - start
            }
        }
        return out
    }

    /** 開始符号を除いた範囲ごとに呼ぶ。 */
    private inline fun forEachNal(data: ByteArray, block: (start: Int, end: Int) -> Unit) {
        var nal = -1
        var i = 0
        while (i + 2 < data.size) {
            if ((data[i + 2].toInt() and 0xff) > 1) {
                i += 3
            } else if (data[i].toInt() == 0 && data[i + 1].toInt() == 0 && data[i + 2].toInt() == 1) {
                if (nal in 0..<trimZeros(data, nal, i)) block(nal, trimZeros(data, nal, i))
                nal = i + 3
                i += 3
            } else {
                i++
            }
        }
        if (nal in 0..<data.size) block(nal, trimZeros(data, nal, data.size))
    }

    /** NAL は 0 で終わらない（規格 7.4.1）。後ろの 0 は、次の開始符号の一部か詰め物。 */
    private fun trimZeros(data: ByteArray, from: Int, end: Int): Int {
        var e = end
        while (e > from && data[e - 1].toInt() == 0) e--
        return e
    }
}
