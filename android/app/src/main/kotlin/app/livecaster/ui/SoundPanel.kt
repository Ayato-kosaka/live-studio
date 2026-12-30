package app.livecaster.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.remote.Feature
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Layer
import app.livecaster.media.MicDevice
import app.livecaster.store.AppSettings
import app.livecaster.store.SoundSettings
import app.livecaster.ui.icons.AppIcons

/** 音の全部（F-08・F-29）。音量は、いまの場面で使っているものだけを出す。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SoundPanel(model: AppViewModel, settings: AppSettings, onClose: () -> Unit) {
    val scenes by model.scenes.collectAsStateWithLifecycle()
    val microphones by model.controller.microphones.collectAsStateWithLifecycle()
    var sound by remember { mutableStateOf(settings.sound) }
    fun show(next: SoundSettings) {
        sound = next
        model.controller.showSound(next)
    }
    fun save(next: SoundSettings = sound) {
        sound = next
        model.changeSound { next }
    }
    BottomPanel("音", onClose) {
        // 選んだマイクが抜けているときも、端末のマイクだけになったことが分かるように出す。
        if (model.isOn(Feature.EXTERNAL_MIC) && (microphones.size > 1 || sound.microphone != null)) {
            val used = microphones.firstOrNull { it.key == sound.microphone } ?: microphones.firstOrNull { it.kind == MicDevice.Kind.BUILT_IN }
            Text("使うマイク", style = MaterialTheme.typography.bodyMedium)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                microphones.forEach { mic ->
                    ChoiceChip(microphoneText(mic), selected = mic == used, onClick = { save(sound.copy(microphone = mic.key.takeIf { mic.kind != MicDevice.Kind.BUILT_IN })) })
                }
            }
        }
        if (model.isOn(Feature.NOISE_REDUCTION)) {
            SwitchRow(
                "まわりの雑音を減らす",
                sound.noiseReduction,
                { on -> save(sound.copy(noiseReduction = on)) },
                description = "風や車の音を小さくします。声が少し細くなります",
                horizontalPadding = 0.dp,
            )
        }
        val layers = scenes.active.layers.filter { it.visible }
        Volume("マイク", sound.mic, { show(sound.copy(mic = it)) }, ::save)
        if (layers.any { it is Layer.Alert }) Volume("投げ銭の通知", sound.alert, { show(sound.copy(alert = it)) }, ::save)
        if (layers.any { it is Layer.Playlist }) Volume("動画と曲の貼り付け", sound.playlist, { show(sound.copy(playlist = it)) }, ::save)
        layers.filterIsInstance<Layer.Feed>().forEach { feed ->
            val name = when (feed.source) {
                FeedSource.EXTERNAL_CAMERA -> "外部カメラ"
                FeedSource.SCREEN -> "端末の画面の音"
            }
            Volume(name, sound.feed(feed.source), { show(sound.withFeed(feed.source, it)) }, ::save)
        }
        if (model.isOn(Feature.BGM)) BgmSection(model, settings)
    }
}

@Composable
internal fun Volume(label: String, value: Float, onChange: (Float) -> Unit, onFinished: () -> Unit) = LabeledSlider(
    label,
    value,
    // 元のままの音量に戻しやすいように、近くでは吸い付ける。
    { onChange(if (it in 0.95f..1.05f) 1f else it) },
    range = 0f..SoundSettings.MAX_VOLUME,
    valueText = "${Math.round(value * 100)}%",
    onFinished = onFinished,
)

private fun microphoneText(mic: MicDevice): String = when (mic.kind) {
    MicDevice.Kind.BUILT_IN -> "端末のマイク"
    MicDevice.Kind.WIRED -> "有線のマイク"
    MicDevice.Kind.USB -> mic.name.ifBlank { "USB のマイク" }
    MicDevice.Kind.BLUETOOTH -> mic.name.ifBlank { "Bluetooth のマイク" }
}

/** BGM（F-08・F-29）。上から順に流す。 */
@Composable
private fun BgmSection(model: AppViewModel, settings: AppSettings) {
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments(), model::addBgm)
    val bgm = settings.bgm
    LabeledAction("BGM", if (bgm.tracks.isEmpty()) "流していません" else "${bgm.tracks.size}曲を順に流しています") {
        if (bgm.tracks.isNotEmpty()) SecondaryButton("止める", onClick = { model.removeBgm(bgm.tracks) })
        if (bgm.tracks.size < AppViewModel.MAX_BGM_TRACKS) {
            SecondaryButton(if (bgm.tracks.isEmpty()) "曲を選ぶ" else "足す", onClick = { picker.launch(arrayOf("audio/*")) })
        }
    }
    if (bgm.tracks.isEmpty()) return
    if (bgm.tracks.size > 1) {
        bgm.tracks.forEachIndexed { at, track ->
            OrderedRow(
                name = track.title,
                onUp = if (at == 0) null else ({ model.changeBgm { it.copy(tracks = it.tracks.moved(at, at - 1)) } }),
                onRemove = { model.removeBgm(listOf(track)) },
            )
        }
    } else {
        Text(bgm.tracks.single().title, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
    var volume by remember(bgm.volume) { mutableFloatStateOf(bgm.volume) }
    LabeledSlider("BGM の音量", volume, { volume = it }, onFinished = { model.changeBgm { it.copy(volume = volume) } }, valueText = "${Math.round(volume * 100)}%")
    SwitchRow("くり返す", bgm.loop, { on -> model.changeBgm { it.copy(loop = on) } }, horizontalPadding = 0.dp)
    SwitchRow("話しているあいだは小さくする", bgm.duckWhileSpeaking, { on -> model.changeBgm { it.copy(duckWhileSpeaking = on) } }, horizontalPadding = 0.dp)
}

/** 並びの1行。上へ動かす・外す。 */
@Composable
fun OrderedRow(name: String, onUp: (() -> Unit)?, onRemove: () -> Unit, leading: @Composable () -> Unit = { Icon(AppIcons.MusicNote, contentDescription = null, tint = Palette.TextMuted) }) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp), modifier = Modifier.fillMaxWidth()) {
        leading()
        Text(name, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        IconButton(onClick = onUp ?: { }, enabled = onUp != null) { Icon(AppIcons.KeyboardArrowUp, contentDescription = "${name}を先にする") }
        IconButton(onClick = onRemove) { Icon(AppIcons.Close, contentDescription = "${name}を外す") }
    }
}

fun <T> List<T>.moved(from: Int, to: Int): List<T> = toMutableList().apply { add(to, removeAt(from)) }

