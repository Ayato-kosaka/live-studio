package app.livecaster.media.gl

import app.livecaster.core.scene.EffectSettings

/**
 * 明るさ・コントラスト・彩度・色温度を、行列1つと中間の持ち上げ1つにまとめる。
 * つまみをいくつ動かしても、GPU の計算は増えない。
 */
internal class ColorAdjust(
    /** 列優先 4x4。`rgb' = matrix * (rgb, 1)`。 */
    val matrix: FloatArray,
    val lift: Float,
) {
    /** シェーダーと同じ計算。試験で GPU の結果と突き合わせる。 */
    fun apply(r: Float, g: Float, b: Float): FloatArray = FloatArray(3) { row ->
        val c = (matrix[row] * r + matrix[4 + row] * g + matrix[8 + row] * b + matrix[12 + row]).coerceIn(0f, 1f)
        c + lift * c * (1 - c)
    }

    companion object {
        private const val LR = 0.2126f
        private const val LG = 0.7152f
        private const val LB = 0.0722f

        /** 何もしないなら null（計算ごと外す）。美肌の強さはここでは見ない。 */
        fun of(e: EffectSettings): ColorAdjust? {
            if (e.brightness == 0f && e.contrast == 0f && e.saturation == 0f && e.warmth == 0f) return null
            val gainR = 1f + 0.12f * e.warmth
            val gainB = 1f - 0.16f * e.warmth
            val s = if (e.saturation < 0) 1f + e.saturation else 1f + 0.6f * e.saturation
            val k = 1f + 0.4f * e.contrast
            val gains = floatArrayOf(gainR, 1f, gainB)
            val luma = floatArrayOf(LR, LG, LB)
            val m = FloatArray(16)
            for (row in 0..2) {
                for (col in 0..2) {
                    val saturated = (1 - s) * luma[col] + if (row == col) s else 0f
                    m[col * 4 + row] = k * saturated * gains[col]
                }
                m[12 + row] = 0.5f * (1 - k)
            }
            m[15] = 1f
            // 絶対値が 1 を超えると明暗が逆転する。
            return ColorAdjust(m, lift = 0.8f * e.brightness)
        }
    }
}
