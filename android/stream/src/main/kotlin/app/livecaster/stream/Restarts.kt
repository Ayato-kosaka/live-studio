package app.livecaster.stream

import app.livecaster.core.encoded.EncodedFrame.Kind
import kotlin.math.abs

/**
 * 符号化器の作り直しで元の時刻が 0 に戻ったことを見つけ、映像と音の両方を同じだけずらす。
 *
 * 映像と音は、それぞれの前の時刻と比べる。互いに比べると、熱などで片方だけが遅れて出てきたのを作り直しと取り違え、
 * 遅れるたびに配信の時刻が先へ飛ぶ。
 */
internal class Restarts {
    private var offsetUs = 0L
    private val offsets = LongArray(Kind.entries.size)
    private val lastUs = LongArray(Kind.entries.size) { -1 }

    /** はじめから決まっているずれを置く。 */
    fun begin(offsetUs: Long) {
        this.offsetUs = offsetUs
        offsets.fill(offsetUs)
        lastUs.fill(-1)
    }

    /** ずらした時刻を返す。[newestUs] は、これまでに返したいちばん新しい時刻。戻っていたら [continueAtUs] から続ける。 */
    fun map(kind: Kind, ptsUs: Long, newestUs: Long, continueAtUs: () -> Long): Long {
        val i = kind.ordinal
        val last = lastUs[i]
        lastUs[i] = ptsUs
        if (offsets[i] != offsetUs) {
            // もう片方が先に作り直された。前の回の残りか、新しい回の始まりかは、続きとして近い方で決める。
            val fresh = abs(ptsUs + offsetUs - newestUs) < abs(ptsUs + offsets[i] - newestUs)
            if (last < 0 || ptsUs < last || fresh) offsets[i] = offsetUs
        } else if (last >= 0 && ptsUs < last - RESTART_US) {
            offsetUs = continueAtUs() - ptsUs
            offsets[i] = offsetUs
        }
        return ptsUs + offsets[i]
    }

    private companion object {
        const val RESTART_US = 2_000_000L
    }
}
