package app.livecaster.core.control

/**
 * 1段戻すまでの待ち。ふだんは [baseMs]。戻してから [relapseWindowMs] のうちにまた悪くなったら倍にし（最大 [MAX_FACTOR] 倍）、
 * 戻したあと [relapseWindowMs] 悪くならなければ [baseMs] に戻す。[baseMs] より短くなることは無い。
 */
internal class RecoveryWait(private val baseMs: Long, private val relapseWindowMs: Long) {
    private var factor = 1

    /** 最後に戻した時刻。そのあと悪くなったら null（続けて悪くなっても、倍にするのは1度だけ）。 */
    private var recoveredAtMs: Long? = null

    fun currentMs(atMs: Long): Long {
        settle(atMs)
        return baseMs * factor
    }

    fun onRecovered(atMs: Long) {
        settle(atMs)
        recoveredAtMs = atMs
    }

    fun onWorse(atMs: Long) {
        settle(atMs)
        if (recoveredAtMs != null) factor = minOf(factor * 2, MAX_FACTOR)
        recoveredAtMs = null
    }

    private fun settle(atMs: Long) {
        val recovered = recoveredAtMs ?: return
        if (atMs - recovered >= relapseWindowMs) {
            factor = 1
            recoveredAtMs = null
        }
    }

    companion object {
        const val MAX_FACTOR = 8
    }
}
