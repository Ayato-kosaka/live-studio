package app.livecaster.media.face

import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FaceShape
import app.livecaster.core.scene.SkinCare

/** 1コマに描く顔の補正。熱で落としたあとの、実際の強さ。 */
internal class FaceLook(
    val shape: FaceShape,
    val smoothing: Float,
    val skin: SkinCare,
    val makeup: MakeupLook?,
    /** 部位ごとの濃さ（唇・頬・まゆ・まぶた・アイライン）。 */
    val makeupAmounts: FloatArray,
    val accessory: Accessory?,
    val accessoryOpacity: Float,
    /** 毎秒何回、顔を探すか。 */
    val lookupsPerSec: Int,
) {
    val hasSkin: Boolean get() = smoothing > 0f || !skin.isNeutral
}

/**
 * 熱と設定から、いま描く [FaceLook] を決める。熱いときは 飾り → メイク → 肌 → 形 の順に消し、冷えたら戻す。
 * 視聴者に「顔が変わった」と見せないよう、どれも1秒かけて変え、前の組が消え終わるまで次を始めない。
 * 利用者がつまみを動かしたときは、すぐ変える。
 */
internal class FaceBudget {
    private val left = FloatArray(4) { 1f }
    private var lastMs: Long? = null

    /** 何も描かないなら null。顔を探すことも、下ごしらえもしない。 */
    fun next(settings: EffectSettings, quality: QualityState, nowMs: Long): FaceLook? {
        val step = lastMs?.let { (nowMs - it).coerceAtLeast(0) / FADE_MS } ?: 1f
        lastMs = nowMs
        val keep = keptGroups(quality)
        for (group in 0 until 4) {
            // 番号の小さい組から消し、大きい組から戻す。
            val wanted = if (group >= 4 - keep) 1f else 0f
            val ready = if (wanted < left[group]) (0 until group).all { left[it] == 0f } else (group + 1 until 4).all { left[it] == 1f }
            if (ready || step >= 1f) left[group] += (wanted - left[group]).coerceIn(-step, step)
        }
        if (!settings.needsFace) return null
        val shape = settings.shape.scaled(left[SHAPE])
        val smoothing = settings.smoothing * left[SKIN]
        val skin = settings.skin.scaled(left[SKIN])
        val m = settings.makeup
        val makeup = MakeupLooks.find(m.look)?.takeIf { m.amount * left[MAKEUP] > 0f }
        val accessory = Accessories.find(settings.accessory)?.takeIf { left[ACCESSORY] > 0f }
        if (shape.isNeutral && smoothing == 0f && skin.isNeutral && makeup == null && accessory == null) return null
        val amount = m.amount * left[MAKEUP]
        return FaceLook(
            shape, smoothing, skin, makeup,
            FloatArray(5) { amount * floatArrayOf(m.lip, m.cheek, m.brow, m.shadow, m.liner)[it] },
            accessory, left[ACCESSORY],
            if (quality.thermalLevel == ThermalLevel.NORMAL) 15 else 10,
        )
    }

    companion object {
        private const val ACCESSORY = 0
        private const val MAKEUP = 1
        private const val SKIN = 2
        private const val SHAPE = 3
        private const val FADE_MS = 1_000f

        /** 残す組の数。境目の温度は `ThermalGovernor` が決める。 */
        fun keptGroups(quality: QualityState): Int = when {
            quality.thermalLevel == ThermalLevel.CRITICAL -> 0
            quality.beauty == BeautyCap.OFF -> 1
            quality.beauty == BeautyCap.LIGHT -> 2
            else -> 4
        }
    }
}

private fun FaceShape.scaled(k: Float) = if (k == 1f) this else FaceShape(
    slim * k, chin * k, jaw * k, cheekbone * k, forehead * k, eyeSize * k, eyeDistance * k, eyeTilt * k,
    noseBridge * k, noseWing * k, mouthSize * k, mouthCorner * k,
)

private fun SkinCare.scaled(k: Float) = if (k == 1f) this else SkinCare(
    brightness * k, tone * k, gloss * k, darkCircle * k, smileLine * k, teeth * k, eyes * k, contour * k,
)
