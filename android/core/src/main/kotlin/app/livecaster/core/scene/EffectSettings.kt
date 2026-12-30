package app.livecaster.core.scene

import kotlinx.serialization.Serializable

/**
 * 美肌と色（F-05）。場面とは別に1つだけ持つ（場面を切り替えて顔の見え方が変わらないように）。
 * 強さは 0〜1、増減は -1〜1。輪郭の変形は作らない（仕様3章）。
 */
@Serializable
data class EffectSettings(
    val smoothing: Float = 0f,
    val brightness: Float = 0f,
    val contrast: Float = 0f,
    val saturation: Float = 0f,
    /** 正で暖かく、負で青く。 */
    val warmth: Float = 0f,
    /** 選んだプリセットの名前。手で動かしたら null。 */
    val preset: String? = null,
) {
    init {
        require(smoothing in 0f..1f)
        require(listOf(brightness, contrast, saturation, warmth).all { it in -1f..1f })
    }

    /** 何もしない設定。このとき描画の側は美肌の計算を丸ごと外す（切ると費用ゼロ）。 */
    val isNeutral: Boolean
        get() = smoothing == 0f && brightness == 0f && contrast == 0f && saturation == 0f && warmth == 0f
}
