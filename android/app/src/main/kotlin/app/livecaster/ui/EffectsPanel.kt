package app.livecaster.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FaceShape
import app.livecaster.core.scene.FilterChoice
import app.livecaster.core.scene.Makeup
import app.livecaster.core.scene.SkinCare
import app.livecaster.live.Stage
import app.livecaster.media.EffectCatalog
import app.livecaster.media.EffectChoice
import app.livecaster.media.InsetMode
import app.livecaster.store.AppSettings
import kotlin.math.abs
import kotlin.math.roundToInt

private enum class EffectTab(val label: String) {
    PRESET("おすすめ"),
    SHAPE("顔の形"),
    SKIN("肌"),
    MAKEUP("メイク"),
    FILTER("フィルター"),
    ACCESSORY("飾り"),
    COLOR("色あい"),
}

/** つまみ1つ。[both] は真ん中が 0 のもの。 */
private class Dial(
    val label: String,
    val both: Boolean = false,
    val max: Float = 1f,
    val get: (EffectSettings) -> Float,
    val set: (EffectSettings, Float) -> EffectSettings,
)

private fun shape(label: String, both: Boolean = false, get: (FaceShape) -> Float, set: FaceShape.(Float) -> FaceShape) =
    Dial(label, both, get = { get(it.shape) }, set = { e, v -> e.copy(shape = e.shape.set(v)) })

private fun skin(label: String, both: Boolean = false, get: (SkinCare) -> Float, set: SkinCare.(Float) -> SkinCare) =
    Dial(label, both, get = { get(it.skin) }, set = { e, v -> e.copy(skin = e.skin.set(v)) })

private fun makeup(label: String, max: Float = 1.5f, get: (Makeup) -> Float, set: Makeup.(Float) -> Makeup) =
    Dial(label, max = max, get = { get(it.makeup) }, set = { e, v -> e.copy(makeup = e.makeup.set(v)) })

private val SHAPE_DIALS = listOf(
    shape("小顔", get = { it.slim }) { copy(slim = it) },
    shape("目の大きさ", get = { it.eyeSize }) { copy(eyeSize = it) },
    shape("えら", get = { it.jaw }) { copy(jaw = it) },
    shape("あご先", both = true, get = { it.chin }) { copy(chin = it) },
    shape("頬骨", get = { it.cheekbone }) { copy(cheekbone = it) },
    shape("額", both = true, get = { it.forehead }) { copy(forehead = it) },
    shape("目の間隔", both = true, get = { it.eyeDistance }) { copy(eyeDistance = it) },
    shape("目尻", both = true, get = { it.eyeTilt }) { copy(eyeTilt = it) },
    shape("鼻筋", get = { it.noseBridge }) { copy(noseBridge = it) },
    shape("小鼻", get = { it.noseWing }) { copy(noseWing = it) },
    shape("口の大きさ", both = true, get = { it.mouthSize }) { copy(mouthSize = it) },
    shape("口角", get = { it.mouthCorner }) { copy(mouthCorner = it) },
)

private val SKIN_DIALS = listOf(
    Dial("なめらかさ", get = { it.smoothing }, set = { e, v -> e.copy(smoothing = v) }),
    skin("肌の明るさ", both = true, get = { it.brightness }) { copy(brightness = it) },
    skin("血色", both = true, get = { it.tone }) { copy(tone = it) },
    skin("つや", get = { it.gloss }) { copy(gloss = it) },
    skin("くま", get = { it.darkCircle }) { copy(darkCircle = it) },
    skin("ほうれい線", get = { it.smileLine }) { copy(smileLine = it) },
    skin("歯", get = { it.teeth }) { copy(teeth = it) },
    skin("瞳", get = { it.eyes }) { copy(eyes = it) },
    skin("立体感", get = { it.contour }) { copy(contour = it) },
)

private val MAKEUP_DIALS = listOf(
    makeup("全体", max = 1f, get = { it.amount }) { copy(amount = it) },
    makeup("唇", get = { it.lip }) { copy(lip = it) },
    makeup("チーク", get = { it.cheek }) { copy(cheek = it) },
    makeup("まゆ", get = { it.brow }) { copy(brow = it) },
    makeup("まぶた", get = { it.shadow }) { copy(shadow = it) },
    makeup("アイライン", get = { it.liner }) { copy(liner = it) },
)

private val COLOR_DIALS = listOf(
    Dial("明るさ", both = true, get = { it.brightness }, set = { e, v -> e.copy(brightness = v) }),
    Dial("くっきり", both = true, get = { it.contrast }, set = { e, v -> e.copy(contrast = v) }),
    Dial("鮮やかさ", both = true, get = { it.saturation }, set = { e, v -> e.copy(saturation = v) }),
    Dial("あたたかさ", both = true, get = { it.warmth }, set = { e, v -> e.copy(warmth = v) }),
)

private val FILTER_DIAL = Dial("濃さ", get = { it.filter?.amount ?: 0f }, set = { e, v -> e.copy(filter = e.filter?.copy(amount = v)) })

/** 補正（F-05）。動かしているあいだも映像にそのまま出る。顔が隠れないように、つまみは選んだ1つだけを出す。 */
@Composable
fun EffectsPanel(model: AppViewModel, settings: AppSettings, onClose: () -> Unit) {
    val remote by model.remote.collectAsStateWithLifecycle()
    val status by model.status.collectAsStateWithLifecycle()
    var effects by remember { mutableStateOf(settings.effects) }
    var tab by rememberSaveable { mutableStateOf(EffectTab.PRESET) }
    var comparing by remember { mutableStateOf(false) }

    fun show(next: EffectSettings, save: Boolean) {
        effects = next
        comparing = false
        // 前と同じものを選び直したときは、保存しても何も流れない。「補正前」を見せたままにしないよう、必ず映像へ渡す。
        model.controller.showEffects(next)
        if (save) model.setEffects(next)
    }
    fun compare(on: Boolean) {
        comparing = on
        model.controller.showEffects(if (on) EffectSettings() else effects)
    }
    val restore by rememberUpdatedState { if (comparing) model.controller.showEffects(effects) }
    DisposableEffect(Unit) { onDispose { restore() } }

    @Composable
    fun dials(all: List<Dial>) = Dials(all, effects, onChange = { show(it.copy(preset = null), save = false) }, onFinished = { model.setEffects(effects) })

    BottomPanel(
        "補正",
        onClose,
        // 配信中は、補正の無い顔が視聴者に届いてしまうので出さない。
        trailing = if (status.stage == Stage.PREPARING && !effects.isNeutral) {
            { ChoiceChip("補正前を見る", selected = comparing, onClick = { compare(!comparing) }) }
        } else {
            null
        },
    ) {
        if (status.inset.mode != InsetMode.OFF) {
            Text("補正は、前のカメラの顔に掛かります", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
        }
        ScrollingRow {
            EffectTab.entries.forEach { TabLabel(it.label, selected = it == tab) { tab = it } }
        }
        when (tab) {
            EffectTab.PRESET -> ScrollingRow {
                ChoiceChip("なし", selected = effects.isNeutral, onClick = { show(EffectSettings(), save = true) })
                remote.presets.forEach { preset ->
                    ChoiceChip(preset.name, selected = effects.preset == preset.name, onClick = { show(preset.effects.copy(preset = preset.name), save = true) })
                }
            }
            EffectTab.SHAPE -> dials(SHAPE_DIALS)
            EffectTab.SKIN -> dials(SKIN_DIALS)
            EffectTab.MAKEUP -> {
                Choices(EffectCatalog.makeup, effects.makeup.look) { id ->
                    show(effects.copy(makeup = if (id == null) Makeup.NONE else effects.makeup.copy(look = id), preset = null), save = true)
                }
                if (effects.makeup.look != null) dials(MAKEUP_DIALS)
            }
            EffectTab.FILTER -> {
                Choices(EffectCatalog.filters, effects.filter?.id) { id ->
                    show(effects.copy(filter = id?.let { FilterChoice(it, effects.filter?.amount ?: FilterChoice(it).amount) }, preset = null), save = true)
                }
                if (effects.filter != null) dials(listOf(FILTER_DIAL))
            }
            EffectTab.ACCESSORY -> Choices(EffectCatalog.accessories, effects.accessory) { id ->
                show(effects.copy(accessory = id, preset = null), save = true)
            }
            EffectTab.COLOR -> dials(COLOR_DIALS)
        }
    }
}

@Composable
private fun ScrollingRow(content: @Composable RowScope.() -> Unit) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
        content = content,
    )
}

@Composable
private fun TabLabel(text: String, selected: Boolean, onClick: () -> Unit) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .clip(CircleShape)
            .selectable(selected = selected, role = Role.Tab, onClick = onClick)
            .heightIn(min = 44.dp)
            .padding(horizontal = 10.dp),
    ) {
        Text(text, style = MaterialTheme.typography.titleSmall, color = if (selected) Palette.Accent else Palette.TextMuted, maxLines = 1)
    }
}

/** 「なし」と、色の見本が付いた一覧。 */
@Composable
private fun Choices(all: List<EffectChoice>, selected: String?, onChoose: (String?) -> Unit) = ScrollingRow {
    ChoiceChip("なし", selected = selected == null, onClick = { onChoose(null) })
    all.forEach { choice ->
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            choice.tint?.let { Box(Modifier.size(14.dp).clip(CircleShape).background(Color(0xFF000000 or it.toLong()))) }
            ChoiceChip(choice.label, selected = selected == choice.id, onClick = { onChoose(choice.id) })
        }
    }
}

/** 項目を選んで、1本のつまみで動かす。使っている項目には値を添える。 */
@Composable
private fun Dials(all: List<Dial>, effects: EffectSettings, onChange: (EffectSettings) -> Unit, onFinished: () -> Unit) {
    var chosen by rememberSaveable(all.first().label) { mutableStateOf(0) }
    val dial = all[chosen]
    if (all.size > 1) {
        ScrollingRow {
            all.forEachIndexed { i, each ->
                val value = (each.get(effects) * 100).roundToInt()
                ChoiceChip(if (value == 0) each.label else "${each.label} $value", selected = i == chosen, onClick = { chosen = i })
            }
        }
    }
    val value = dial.get(effects)
    val shown = (value * 100).roundToInt()
    LabeledSlider(
        dial.label,
        value,
        // 0 の近くでは 0 に吸い付け、「切ったつもりで切れていない」を防ぐ。
        { onChange(dial.set(effects, if (abs(it) < 0.04f) 0f else it)) },
        range = if (dial.both) -1f..1f else 0f..dial.max,
        valueText = if (dial.both && shown > 0) "+$shown" else "$shown",
        onFinished = onFinished,
    )
}
