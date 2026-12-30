package app.livecaster.media.gl

import app.livecaster.core.control.BeautyCap

/** 美肌の計算のしかた。[strength] が 0 のときは [BeautyPlan] そのものを作らない。 */
internal data class BeautyPlan(
    val strength: Float,
    /** 画面の何分の1の解像度でぼかすか。 */
    val downscale: Int,
    val taps: Int,
) {
    companion object {
        val TAPS = listOf(8, 16)

        /** 最大でも元の肌理を少し残す。1 にするとのっぺりする。 */
        private const val MAX_MIX = 0.85f
        private const val LIGHT_LIMIT = 0.6f

        /** 利用者の強さを、熱の制御が許す範囲に収めた目標。 */
        fun targetStrength(smoothing: Float, cap: BeautyCap): Float = when (cap) {
            BeautyCap.OFF -> 0f
            BeautyCap.LIGHT -> minOf(smoothing, LIGHT_LIMIT)
            BeautyCap.FULL -> smoothing
        }

        fun of(strength: Float, cap: BeautyCap): BeautyPlan? = when {
            strength <= 0f -> null
            cap == BeautyCap.FULL -> BeautyPlan(strength * MAX_MIX, downscale = 2, taps = 16)
            // 消えていく途中も、軽い方の計算で足りる。
            else -> BeautyPlan(strength * MAX_MIX, downscale = 3, taps = 8)
        }
    }
}

/** 強さをゆっくり変える。熱で美肌を切った瞬間に、視聴者に「顔が変わった」と見せないため。 */
internal class StrengthFader(private val fullChangeMs: Long = 1_000) {
    private var value = 0f
    private var lastMs: Long? = null

    fun next(target: Float, nowMs: Long): Float {
        val last = lastMs
        lastMs = nowMs
        value = if (last == null) {
            target
        } else {
            val step = (nowMs - last).coerceAtLeast(0).toFloat() / fullChangeMs
            if (target > value) minOf(target, value + step) else maxOf(target, value - step)
        }
        return value
    }
}
