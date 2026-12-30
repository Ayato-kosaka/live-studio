package app.livecaster.media

import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FaceShape
import app.livecaster.core.scene.FilterChoice
import app.livecaster.core.scene.Makeup
import app.livecaster.core.scene.SkinCare

/** ひと押しの組み合わせ1つ。[id] は保存に使うので、[label]（画面の字）を変えても変えない。 */
data class EffectPreset(val id: String, val label: String, val settings: EffectSettings)

/**
 * 用意してある組み合わせ（F-05）。顔の形・肌・メイク・色を、[EffectSettings] のつまみの組み合わせだけで作る。
 * 選んだあとに手で動かせる。弱い順に並べ、色だけのものを後ろに置く。値の理由は `docs/beauty.md`。
 */
object EffectPresets {
    val all: List<EffectPreset> = listOf(
        preset(
            "natural", "ナチュラル",
            EffectSettings(
                smoothing = 0.6f, brightness = 0.05f,
                shape = FaceShape(slim = 0.65f, jaw = 0.35f, eyeSize = 0.5f, noseWing = 0.35f),
                skin = SkinCare(brightness = 0.3f, tone = 0.1f, darkCircle = 0.7f, smileLine = 0.5f, teeth = 0.3f, eyes = 0.4f, contour = 0.2f),
            ),
        ),
        preset(
            "clear", "すっぴん風",
            EffectSettings(
                smoothing = 0.65f,
                shape = FaceShape(slim = 0.75f, jaw = 0.4f, eyeSize = 0.6f, noseWing = 0.35f),
                skin = SkinCare(brightness = 0.3f, tone = 0.2f, gloss = 0.5f, darkCircle = 0.7f, smileLine = 0.6f, teeth = 0.5f, eyes = 0.4f),
                makeup = Makeup("dew", 0.7f),
            ),
        ),
        preset(
            "sweet", "愛らしく",
            EffectSettings(
                smoothing = 0.65f,
                shape = FaceShape(slim = 0.85f, chin = 0.2f, jaw = 0.4f, eyeSize = 0.8f, eyeTilt = -0.15f, noseWing = 0.4f, mouthCorner = 0.4f),
                skin = SkinCare(brightness = 0.35f, tone = 0.2f, gloss = 0.4f, darkCircle = 0.7f, smileLine = 0.7f, teeth = 0.6f, eyes = 0.6f),
                makeup = Makeup("sakura", 0.85f),
            ),
        ),
        preset(
            "crisp", "凛と",
            EffectSettings(
                smoothing = 0.5f,
                shape = FaceShape(slim = 0.75f, chin = -0.15f, jaw = 0.6f, cheekbone = 0.3f, eyeSize = 0.5f, eyeTilt = 0.35f, noseBridge = 0.6f, noseWing = 0.4f),
                skin = SkinCare(brightness = 0.15f, darkCircle = 0.6f, smileLine = 0.6f, teeth = 0.5f, eyes = 0.5f, contour = 0.6f),
                makeup = Makeup("chestnut", 0.7f),
            ),
        ),
        preset(
            "gala", "華やか",
            EffectSettings(
                smoothing = 0.7f,
                shape = FaceShape(slim = 0.9f, chin = 0.1f, jaw = 0.5f, cheekbone = 0.25f, eyeSize = 0.75f, eyeTilt = 0.2f, noseBridge = 0.5f, noseWing = 0.5f, mouthCorner = 0.3f),
                skin = SkinCare(brightness = 0.35f, tone = 0.1f, gloss = 0.5f, darkCircle = 0.8f, smileLine = 0.8f, teeth = 0.7f, eyes = 0.7f, contour = 0.5f),
                makeup = Makeup("rose", 0.9f),
            ),
        ),
        preset("warm", "あたたかく", EffectSettings(smoothing = 0.3f, brightness = 0.1f, warmth = 0.35f)),
        preset("cool", "すっきり", EffectSettings(smoothing = 0.3f, brightness = 0.1f, contrast = 0.1f, warmth = -0.25f)),
        preset("night", "夜の街", EffectSettings(smoothing = 0.35f, brightness = 0.3f, filter = FilterChoice("yozora", 0.7f))),
        preset("mono", "モノクロ", EffectSettings(smoothing = 0.2f, filter = FilterChoice("sumi", 1f))),
    )

    fun find(id: String?): EffectPreset? = all.firstOrNull { it.id == id }

    private fun preset(id: String, label: String, settings: EffectSettings) = EffectPreset(id, label, settings.copy(preset = id))
}
