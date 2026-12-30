package app.livecaster.media.face

import kotlin.math.PI
import kotlin.math.abs

/**
 * 止まっているときは揺れを消し、動いたときは遅れないようにする低域通過（One Euro Filter、Casiez ほか 2012）。
 * 値をまとめて扱う。論文の式を自分で書いたもの。
 */
internal class OneEuro(
    size: Int,
    private val minCutoffHz: Float,
    private val beta: Float,
    private val speedCutoffHz: Float = 1.5f,
) {
    val value = FloatArray(size)

    /** 1秒あたりの動き。 */
    val speed = FloatArray(size)
    private var started = false

    fun reset() {
        started = false
    }

    fun next(input: FloatArray, dtSec: Float) {
        if (!started || dtSec <= 0f) {
            input.copyInto(value)
            speed.fill(0f)
            started = true
            return
        }
        val forSpeed = weight(speedCutoffHz, dtSec)
        for (i in value.indices) {
            speed[i] += forSpeed * ((input[i] - value[i]) / dtSec - speed[i])
            value[i] += weight(minCutoffHz + beta * abs(speed[i]), dtSec) * (input[i] - value[i])
        }
    }

    private fun weight(cutoffHz: Float, dtSec: Float): Float {
        val r = 2f * PI.toFloat() * cutoffHz * dtSec
        return r / (r + 1f)
    }
}
