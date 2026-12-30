package app.livecaster.core.scene

import kotlinx.serialization.Serializable

/**
 * 顔の形（F-05）。0 で何も変えない。0〜1 の項目は片方向、-1〜1 の項目は両方向。
 * 値の意味と、どれだけ動くかは `docs/beauty.md`。iPhone でも同じ名前・同じ範囲を使う。
 */
@Serializable
data class FaceShape(
    /** 小顔。輪郭の全体を内へ寄せる。 */
    val slim: Float = 0f,
    /** あご先。正で短く、負で長く。 */
    val chin: Float = 0f,
    val jaw: Float = 0f,
    val cheekbone: Float = 0f,
    /** 額。正で狭く、負で広く。 */
    val forehead: Float = 0f,
    /** 目の大きさ。 */
    val eyeSize: Float = 0f,
    /** 目の間隔。正で広く、負で狭く。 */
    val eyeDistance: Float = 0f,
    /** 目尻。正で上げ、負で下げる。 */
    val eyeTilt: Float = 0f,
    /** 鼻筋。細くして、まっすぐな光を通す。 */
    val noseBridge: Float = 0f,
    /** 小鼻。 */
    val noseWing: Float = 0f,
    /** 口の大きさ。正で大きく、負で小さく。 */
    val mouthSize: Float = 0f,
    /** 口角。 */
    val mouthCorner: Float = 0f,
) {
    init {
        require(listOf(slim, jaw, cheekbone, eyeSize, noseBridge, noseWing, mouthCorner).all { it in 0f..1f })
        require(listOf(chin, forehead, eyeDistance, eyeTilt, mouthSize).all { it in -1f..1f })
    }

    val isNeutral: Boolean get() = this == NONE

    companion object {
        val NONE = FaceShape()
    }
}

/** 肌と顔の光。なめらかさは [EffectSettings.smoothing]。 */
@Serializable
data class SkinCare(
    /** 肌の明るさ。負で落ち着かせる。 */
    val brightness: Float = 0f,
    /** 血色。正で桃色、負で小麦色へ。 */
    val tone: Float = 0f,
    val gloss: Float = 0f,
    /** 目の下のくま。 */
    val darkCircle: Float = 0f,
    /** ほうれい線。 */
    val smileLine: Float = 0f,
    val teeth: Float = 0f,
    /** 白目と、瞳のくっきり。 */
    val eyes: Float = 0f,
    /** 立体感。頬の下とあごに影、鼻と額に光。 */
    val contour: Float = 0f,
) {
    init {
        require(listOf(brightness, tone).all { it in -1f..1f })
        require(listOf(gloss, darkCircle, smileLine, teeth, eyes, contour).all { it in 0f..1f })
    }

    val isNeutral: Boolean get() = this == NONE

    companion object {
        val NONE = SkinCare()
    }
}

/** メイク。[look] は組み合わせの ID（一覧は media の `MakeupLooks`）。各部位は、その組み合わせの濃さに対する倍率。 */
@Serializable
data class Makeup(
    val look: String? = null,
    /** 全体の濃さ。 */
    val amount: Float = 0.7f,
    val lip: Float = 1f,
    val cheek: Float = 1f,
    val brow: Float = 1f,
    val shadow: Float = 1f,
    val liner: Float = 1f,
) {
    init {
        require(amount in 0f..1f)
        require(listOf(lip, cheek, brow, shadow, liner).all { it in 0f..1.5f })
    }

    val isNeutral: Boolean get() = look == null || amount == 0f

    companion object {
        val NONE = Makeup()
    }
}

/** 色のフィルター（3D LUT）。[id] の一覧は media の `ColorFilters`。 */
@Serializable
data class FilterChoice(val id: String, val amount: Float = 0.8f) {
    init {
        require(amount in 0f..1f)
    }
}
