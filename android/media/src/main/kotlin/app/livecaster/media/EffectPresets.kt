package app.livecaster.media

import app.livecaster.core.scene.EffectSettings

/** 色味のプリセット1つ。[id] は保存に使うので、[label]（画面の字）を変えても変えない。 */
data class EffectPreset(val id: String, val label: String, val settings: EffectSettings)

/**
 * 用意してある色味（F-05）。外部の表（LUT）を使わず、[EffectSettings] のつまみの組み合わせだけで作る。
 * 選んだあとに手で動かせ、GPU の費用もどれを選んでも同じ。肌を白くする言い方・作り方はしない。
 */
object EffectPresets {
    val all: List<EffectPreset> = listOf(
        preset("natural", "ナチュラル", smoothing = 0.3f, brightness = 0.1f, saturation = 0.05f),
        preset("bright", "明るく", smoothing = 0.3f, brightness = 0.35f, contrast = -0.05f),
        preset("warm", "あたたかく", smoothing = 0.3f, brightness = 0.1f, warmth = 0.35f),
        preset("cool", "すっきり", smoothing = 0.3f, brightness = 0.1f, contrast = 0.1f, warmth = -0.25f),
        preset("vivid", "あざやか", contrast = 0.15f, saturation = 0.35f),
        preset("night", "夜の街", smoothing = 0.2f, brightness = 0.4f, contrast = 0.1f, warmth = -0.1f),
        preset("mono", "モノクロ", contrast = 0.15f, saturation = -1f),
    )

    fun find(id: String?): EffectPreset? = all.firstOrNull { it.id == id }

    private fun preset(
        id: String,
        label: String,
        smoothing: Float = 0f,
        brightness: Float = 0f,
        contrast: Float = 0f,
        saturation: Float = 0f,
        warmth: Float = 0f,
    ) = EffectPreset(id, label, EffectSettings(smoothing, brightness, contrast, saturation, warmth, preset = id))
}
