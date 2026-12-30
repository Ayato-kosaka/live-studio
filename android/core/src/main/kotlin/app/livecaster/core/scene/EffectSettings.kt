package app.livecaster.core.scene

import kotlinx.serialization.Serializable

/**
 * 顔の補正と色（F-05）。場面とは別に1つだけ持つ（場面を切り替えて顔の見え方が変わらないように）。
 * 強さは 0〜1、増減は -1〜1。保存した設定に無い項目は「何もしない」として読む。
 */
@Serializable
data class EffectSettings(
    /** 肌のなめらかさ。 */
    val smoothing: Float = 0f,
    val brightness: Float = 0f,
    val contrast: Float = 0f,
    val saturation: Float = 0f,
    /** 正で暖かく、負で青く。 */
    val warmth: Float = 0f,
    /** 選んだプリセットの名前。手で動かしたら null。 */
    val preset: String? = null,
    val shape: FaceShape = FaceShape.NONE,
    val skin: SkinCare = SkinCare.NONE,
    val makeup: Makeup = Makeup.NONE,
    val filter: FilterChoice? = null,
    /** 顔に付ける飾りの ID（一覧は media の `Accessories`）。 */
    val accessory: String? = null,
) {
    init {
        require(smoothing in 0f..1f)
        require(listOf(brightness, contrast, saturation, warmth).all { it in -1f..1f })
    }

    /** 顔を探す必要があるか。無ければ、検出もその描画も丸ごと動かさない（切ると費用ゼロ）。 */
    val needsFace: Boolean
        get() = smoothing > 0f || !shape.isNeutral || !skin.isNeutral || !makeup.isNeutral || accessory != null

    /** 何もしない設定。 */
    val isNeutral: Boolean
        get() = !needsFace && brightness == 0f && contrast == 0f && saturation == 0f && warmth == 0f &&
            (filter == null || filter.amount == 0f)
}
