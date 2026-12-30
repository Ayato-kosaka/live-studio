package app.livecaster.media.encode

/** H.264 の Annex B（開始符号区切り）の読み書き。 */
internal object AnnexB {
    private const val SPS = 7
    private const val PPS = 8
    private const val AUD = 9

    class ParameterSets(val sps: ByteArray, val pps: ByteArray)

    /** 符号化器の `csd-0`・`csd-1` から SPS と PPS を取り出す。機種により1つにまとまっていることも、前後に別の NAL があることもある。 */
    fun parameterSets(vararg csd: ByteArray?): ParameterSets? {
        var sps: ByteArray? = null
        var pps: ByteArray? = null
        for (data in csd) {
            if (data == null) continue
            forEachNal(data) { start, end ->
                when (data[start].toInt() and 0x1f) {
                    SPS -> if (sps == null) sps = data.copyOfRange(start, end)
                    PPS -> if (pps == null) pps = data.copyOfRange(start, end)
                }
            }
        }
        return ParameterSets(sps ?: return null, pps ?: return null)
    }

    /**
     * 1画面ぶんを、約束の形（SPS・PPS なし、4バイトの開始符号）にそろえる。画の中身が無ければ null。
     * ほとんどの機種では初めからその形なので、そのときは複製しない。
     */
    fun normalize(data: ByteArray): ByteArray? {
        var size = 0
        var count = 0
        var clean = true
        forEachNal(data) { start, end ->
            if (isParameter(data[start])) {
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
            if (!isParameter(data[start])) {
                out[at + 3] = 1
                data.copyInto(out, at + 4, start, end)
                at += 4 + end - start
            }
        }
        return out
    }

    private fun isParameter(header: Byte) = when (header.toInt() and 0x1f) {
        SPS, PPS, AUD -> true
        else -> false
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
