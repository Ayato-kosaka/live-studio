package app.livecaster.live

import app.livecaster.core.control.FacePart
import app.livecaster.core.control.OptionalLoad
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.control.allows
import app.livecaster.core.control.maxFps
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Scene
import app.livecaster.media.InsetState
import app.livecaster.media.PhotoReason

/** 熱のために、いま落としているもの。 */
enum class HeatCut { RESOLUTION, FPS, ACCESSORY, MAKEUP, SKIN, SHAPE, INSET, CAPTIONS }

/**
 * 熱のために実際に落としているもののうち、利用者が使っているものだけ。何も変わっていなければ空。
 * [target] は熱が無いときの画質、[effects] と [scene] は映像に渡しているもの。
 */
fun heatCuts(quality: QualityState, target: QualityTarget, effects: EffectSettings, scene: Scene, inset: InsetState): Set<HeatCut> = buildSet {
    val level = quality.thermalLevel
    if (level == ThermalLevel.NORMAL) return@buildSet
    // 解像度を下げるのは熱だけ。コマ数は回線でも下がるので、熱の上限と比べる。
    if (quality.resolution < target.resolution) add(HeatCut.RESOLUTION)
    if (level.maxFps < target.fps) add(HeatCut.FPS)
    if (scene.layers.any { it.visible && (it is Layer.Camera || it is Layer.CameraPip) }) {
        if (effects.accessory != null && !quality.allows(FacePart.ACCESSORY)) add(HeatCut.ACCESSORY)
        if (!effects.makeup.isNeutral && !quality.allows(FacePart.MAKEUP)) add(HeatCut.MAKEUP)
        if ((effects.smoothing > 0f || !effects.skin.isNeutral) && !quality.allows(FacePart.SKIN)) add(HeatCut.SKIN)
        if (!effects.shape.isNeutral && !quality.allows(FacePart.SHAPE)) add(HeatCut.SHAPE)
    }
    if (inset.reason == PhotoReason.HEAT) add(HeatCut.INSET)
    if (!level.allows(OptionalLoad.CAPTIONS) && scene.layers.any { it is Layer.Captions && it.visible && it.opacity > 0f }) add(HeatCut.CAPTIONS)
}
