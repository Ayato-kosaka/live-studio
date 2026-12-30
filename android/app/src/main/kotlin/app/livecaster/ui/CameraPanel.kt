package app.livecaster.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.remote.Feature
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.updateLayer
import app.livecaster.live.LiveStatus
import app.livecaster.live.STANDBY_TEXT
import app.livecaster.media.CameraCapabilities
import app.livecaster.media.CameraControls
import app.livecaster.media.WhiteBalance
import app.livecaster.scene.camera
import app.livecaster.scene.withScene
import app.livecaster.store.AppSettings
import app.livecaster.store.AssetKind
import app.livecaster.ui.icons.AppIcons
import java.util.Locale
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.ln

/** カメラの操作（F-28）。この端末のカメラでできないものは出さない。 */
@Composable
fun CameraPanel(model: AppViewModel, settings: AppSettings, status: LiveStatus, onClose: () -> Unit) {
    val scenes by model.scenes.collectAsStateWithLifecycle()
    val camera = remember(scenes) { model.controller.activeCamera() }
    var choosing by rememberSaveable { mutableStateOf(false) }
    if (choosing) {
        AssetPanel(model, setOf(AssetKind.IMAGE, AssetKind.MOTION), onClose = { choosing = false }) { model.setStandbyImage(it.id) }
        return
    }
    BottomPanel(
        "カメラ",
        onClose,
        trailing = if (status.camera.isManual) {
            { SecondaryButton("自動に戻す", icon = AppIcons.Restore, onClick = model.controller::automaticCamera) }
        } else {
            null
        },
    ) {
        if (!status.cameraOff && camera != null && model.isOn(Feature.MANUAL_CAMERA)) Adjustments(model, camera, status.camera)
        if (camera?.hasTorch == true) {
            SwitchRow("ライト", checked = status.camera.torch, onChange = model.controller::setTorch, horizontalPadding = 0.dp)
        } else if (camera?.facing == CameraFacing.FRONT) {
            SwitchRow("ライト", checked = false, onChange = { }, enabled = false, description = "背面のカメラで使えます", horizontalPadding = 0.dp)
        }
        val layer = scenes.active.camera
        if (layer?.facing == CameraFacing.FRONT) {
            SwitchRow(
                "左右を反転する",
                checked = layer.mirrored,
                onChange = { on -> model.changeScenes { it.withScene(it.active.updateLayer(layer.id) { l -> (l as Layer.Camera).copy(mirrored = on) }) } },
                description = if (layer.mirrored) "見ている人には、文字が裏返って見えます" else null,
                horizontalPadding = 0.dp,
            )
        }
        if (camera?.hasStabilization == true) {
            SwitchRow(
                "手ぶれ補正",
                checked = settings.stabilization,
                onChange = { on -> model.change { it.copy(stabilization = on) } },
                description = "画角が少し狭くなります",
                horizontalPadding = 0.dp,
            )
        }
        SwitchRow(
            "カメラを隠す",
            checked = status.cameraOff,
            onChange = model.controller::setCameraOff,
            description = "代わりの絵を出します。声はそのまま入ります",
            horizontalPadding = 0.dp,
        )
        val assets by model.assets.collectAsStateWithLifecycle()
        val standby = assets.firstOrNull { it.id == settings.standbyImageId }
        LabeledAction("隠しているあいだの絵", standby?.let { it.title.ifBlank { "画像" } } ?: "「$STANDBY_TEXT」") {
            if (standby != null) SecondaryButton("外す", onClick = { model.setStandbyImage(null) })
            SecondaryButton("選ぶ", onClick = { choosing = true })
        }
        Text("この画面での映り", style = MaterialTheme.typography.bodyMedium)
        Choice(listOf(false, true), settings.fillPreview, { fill -> model.change { it.copy(fillPreview = fill) } }) { if (it) "画面いっぱい" else "全体" }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Adjustments(model: AppViewModel, camera: CameraCapabilities, controls: CameraControls) {
    if (camera.hasFocusPoint) {
        Text(
            if (controls.focus == null) "映像を押すと、そこにピントを合わせて固定します。" else "ピントを固定しています。",
            style = MaterialTheme.typography.bodyMedium,
            color = Palette.TextMuted,
        )
    }
    val manual = camera.manualExposure
    if (camera.minExposureEv < camera.maxExposureEv) {
        LabeledSlider(
            "カメラの明るさ",
            controls.exposureEv,
            { model.controller.setExposure(if (abs(it) < 0.1f) 0f else it) },
            range = camera.minExposureEv..camera.maxExposureEv,
            // ISO かシャッターを手で決めると、自動の明るさは効かない。
            enabled = controls.iso == null && controls.shutterNs == null,
            valueText = if (abs(controls.exposureEv) < 0.05f) "0" else "%+.1f".format(Locale.ROOT, controls.exposureEv),
        )
    }
    if (manual != null) {
        ManualSlider(
            "ISO",
            controls.iso?.toLong(),
            manual.iso.first.toLong()..manual.iso.last.toLong(),
            onChange = { model.controller.setIso(it?.toInt()) },
            text = Long::toString,
        )
        ManualSlider("シャッター速度", controls.shutterNs, manual.shutterNs, onChange = model.controller::setShutter, text = ::shutterText)
    }
    if (camera.whiteBalances.isNotEmpty()) {
        Text("色合い", style = MaterialTheme.typography.bodyMedium)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            ChoiceChip("自動", selected = controls.whiteBalance == null, onClick = { model.controller.setWhiteBalance(null) })
            WhiteBalance.entries.filter { it in camera.whiteBalances }.forEach { value ->
                ChoiceChip(whiteBalanceText(value), selected = controls.whiteBalance == value, onClick = { model.controller.setWhiteBalance(value) })
            }
        }
    }
}

/** 自動か、手で決めるか。目盛りは倍々に効く（ISO もシャッターも、2倍で1段明るくなるため）。 */
@Composable
private fun ManualSlider(label: String, value: Long?, range: LongRange, onChange: (Long?) -> Unit, text: (Long) -> String) {
    // 1つの値しか使えないカメラでは、決めるものが無い。
    if (range.first >= range.last) return
    val low = ln(range.first.coerceAtLeast(1).toDouble())
    val high = ln(range.last.coerceAtLeast(2).toDouble())
    val at = if (value == null) 0.5f else ((ln(value.coerceAtLeast(1).toDouble()) - low) / (high - low)).toFloat()
    Column {
        LabeledSlider(
            label,
            at,
            { onChange(exp(low + (high - low) * it).toLong().coerceIn(range)) },
            valueText = value?.let(text) ?: "自動",
        )
        if (value != null) SecondaryButton("${label}を自動にする", onClick = { onChange(null) })
    }
}

internal fun shutterText(ns: Long): String {
    val seconds = ns / 1e9
    return if (seconds >= 0.3) "%.1f秒".format(Locale.ROOT, seconds) else "1/${Math.round(1 / seconds)}秒"
}

private fun whiteBalanceText(value: WhiteBalance) = when (value) {
    WhiteBalance.INCANDESCENT -> "電球"
    WhiteBalance.FLUORESCENT -> "蛍光灯"
    WhiteBalance.DAYLIGHT -> "晴れ"
    WhiteBalance.CLOUDY -> "くもり"
    WhiteBalance.SHADE -> "日かげ"
}

/** いまの値と、それを変えるボタン。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun LabeledAction(label: String, value: String, actions: @Composable () -> Unit) {
    FlowRow(
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
        itemVerticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.weight(1f)) {
            Text(label, style = MaterialTheme.typography.bodyLarge)
            Text(value, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { actions() }
    }
}
