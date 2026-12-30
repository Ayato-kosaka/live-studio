package app.livecaster.stream

import kotlin.math.pow
import kotlin.random.Random

/** つなぎ直すまでの間隔（[ReconnectPolicy]）。時計を読まない。 */
internal class Backoff(private val policy: ReconnectPolicy, private val random: Random) {
    private var step = 0

    fun nextDelayMs(): Long {
        val full = (policy.initialDelayMs * policy.multiplier.pow(step)).coerceAtMost(policy.maxDelayMs.toDouble())
        // 頭打ちの後は数えない。24時間つなぎ直し続けても桁があふれないように。
        if (full < policy.maxDelayMs) step++
        return (full * (1 - policy.jitter * random.nextDouble())).toLong().coerceAtLeast(1)
    }

    fun reset() {
        step = 0
    }
}
