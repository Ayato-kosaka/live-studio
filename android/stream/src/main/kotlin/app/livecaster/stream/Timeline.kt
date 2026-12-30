package app.livecaster.stream

import app.livecaster.core.encoded.EncodedFrame.Kind

/**
 * フレームの時刻を、送る時刻（ミリ秒）に直す。接続をまたいで1つを使い続ける。
 *
 * 切れているあいだも元の時刻は進むので、つなぎ直した後は自然に続きになる。
 * 符号化器の作り直しで元の時刻が 0 に戻ったときだけ、ずらして続きにつなげる（戻った時刻を送ると、受け手が絵を捨てる）。
 */
internal class Timeline {
    private val restarts = Restarts()
    private var newestUs = -1L
    private var newestAtMs = 0L
    private val lastMs = LongArray(Kind.entries.size) { -1 }

    fun map(kind: Kind, ptsUs: Long, nowMs: Long): Long {
        val us = restarts.map(kind, ptsUs, newestUs) { newestUs + ((nowMs - newestAtMs) * 1_000).coerceAtLeast(MIN_GAP_US) }
        if (us > newestUs) {
            newestUs = us
            newestAtMs = nowMs
        }
        val ms = (us / 1_000).coerceAtLeast(lastMs[kind.ordinal])
        lastMs[kind.ordinal] = ms
        return ms
    }

    private companion object {
        const val MIN_GAP_US = 20_000L
    }
}
