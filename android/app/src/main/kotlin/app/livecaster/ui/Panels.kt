package app.livecaster.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.input.TextObfuscationMode
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedSecureTextField
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.control.QualityLimit
import app.livecaster.core.remote.Feature
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.Orientation
import app.livecaster.core.youtube.AuthState
import app.livecaster.core.youtube.Privacy
import app.livecaster.device.DeviceState
import app.livecaster.live.LiveStatus
import app.livecaster.live.Stage
import app.livecaster.media.RecordingState
import app.livecaster.scene.camera
import app.livecaster.scene.pip
import app.livecaster.scene.withPip
import app.livecaster.scene.withScene
import app.livecaster.store.AppSettings
import app.livecaster.store.Destination
import app.livecaster.stream.PublishState
import app.livecaster.ui.icons.AppIcons
import java.util.Locale
import kotlin.math.abs
import kotlinx.coroutines.launch

private const val MAX_TITLE = 100

/** 配信先・題・公開範囲。ログインの設定が無い版では、配信キーだけを出す（F-02）。 */
@Composable
fun DestinationPanel(model: AppViewModel, settings: AppSettings, onClose: () -> Unit) {
    val destination = model.destination(settings)
    BottomPanel("配信先", onClose) {
        if (model.canUseAccount) {
            Choice(Destination.entries, destination, { choice -> model.change { it.copy(destination = choice) } }) {
                if (it == Destination.ACCOUNT) "YouTube にログイン" else "配信キー"
            }
        }
        if (destination == Destination.ACCOUNT) AccountSection(model, settings, onClose) else StreamKeySection(model, onClose)
    }
}

/** 設定から開く、配信キーだけの板。 */
@Composable
fun StreamKeyPanel(model: AppViewModel, onClose: () -> Unit) {
    BottomPanel("配信キー", onClose) { StreamKeySection(model, onClose) }
}

@Composable
private fun StreamKeySection(model: AppViewModel, onClose: () -> Unit) {
    val hasKey by model.graph.keys.hasKey.collectAsStateWithLifecycle()
    // 保存すると下の入力欄が消えるので、欄より外側で持つ。欄と一緒に止まると、板が閉じない。
    val scope = rememberCoroutineScope()
    var editing by rememberSaveable { mutableStateOf(false) }
    if (hasKey && !editing) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Icon(AppIcons.Check, contentDescription = null, tint = Palette.Good)
            Text("配信キーを保存してあります", style = MaterialTheme.typography.bodyLarge, modifier = Modifier.weight(1f))
        }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            SecondaryButton("入れ直す", onClick = { editing = true }, modifier = Modifier.weight(1f))
            SecondaryButton("消す", onClick = model::deleteStreamKey, modifier = Modifier.weight(1f), contentColor = MaterialTheme.colorScheme.error)
        }
        return
    }
    val field = rememberTextFieldState()
    var wrong by remember { mutableStateOf(false) }
    // 途中で閉じても、入れかけのキーを残さない。
    DisposableEffect(Unit) { onDispose { field.edit { replace(0, length, "") } } }
    LaunchedEffect(field.text.toString()) { wrong = false }
    Text(
        "YouTube Studio の「ライブ配信」にある配信キーを貼り付けてください。",
        style = MaterialTheme.typography.bodyMedium,
        color = Palette.TextMuted,
    )
    OutlinedSecureTextField(
        state = field,
        label = { Text("配信キー") },
        isError = wrong,
        supportingText = if (wrong) {
            { Text("配信キーの形ではありません。もう一度写してください。") }
        } else {
            null
        },
        textObfuscationMode = TextObfuscationMode.Hidden,
        shape = RoundedCornerShape(14.dp),
        modifier = Modifier.fillMaxWidth(),
    )
    PrimaryButton(
        "保存する",
        enabled = field.text.isNotBlank(),
        onClick = {
            scope.launch {
                if (model.saveStreamKey(field.text.toString())) onClose() else wrong = true
            }
        },
        modifier = Modifier.fillMaxWidth(),
    )
    Text(
        "キーは暗号にして、この端末だけに保存します。ほかの人に見せないでください。",
        style = MaterialTheme.typography.bodyMedium,
        color = Palette.TextMuted,
    )
}

@Composable
private fun AccountSection(model: AppViewModel, settings: AppSettings, onClose: () -> Unit) {
    val auth by model.authState.collectAsStateWithLifecycle()
    val account by model.account.collectAsStateWithLifecycle()
    val consent = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) {
        model.signInFinished(it.resultCode, it.data)
    }
    if (auth != AuthState.SIGNED_IN) {
        Text(
            "ログインすると、題と公開範囲を決めて始められます。コメントもこのアプリで読めます。",
            style = MaterialTheme.typography.bodyMedium,
            color = Palette.TextMuted,
        )
        PrimaryButton(
            "Google でログイン",
            onClick = { model.signIn { consent.launch(IntentSenderRequest.Builder(it).build()) } },
            modifier = Modifier.fillMaxWidth(),
        )
        return
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(AppIcons.Person, contentDescription = null, tint = Palette.TextMuted)
        Text(
            account.channel?.title ?: if (account.loading) "読み込んでいます" else "YouTube",
            style = MaterialTheme.typography.bodyLarge,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f).padding(horizontal = 12.dp),
        )
        IconButton(onClick = model::refreshAccount) { Icon(AppIcons.Restore, contentDescription = "読み直す") }
    }
    account.problem?.let { NoticeBar(it) }
    if (account.active.isNotEmpty()) {
        Text("いま配信中の枠", style = MaterialTheme.typography.labelLarge, color = Palette.Accent)
        account.active.forEach { broadcast ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f).padding(end = 12.dp)) {
                    Text(broadcast.title, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        if (broadcast.autoStop) "映像が途切れると終わる設定です" else privacyText(broadcast.privacy),
                        style = MaterialTheme.typography.bodyMedium,
                        color = if (broadcast.autoStop) Palette.Warning else Palette.TextMuted,
                    )
                }
                SecondaryButton("続きから", onClick = {
                    onClose()
                    model.continueFrom(broadcast)
                })
            }
        }
        Text("新しい配信", style = MaterialTheme.typography.labelLarge, color = Palette.Accent)
    }
    var title by rememberSaveable { mutableStateOf(settings.title) }
    OutlinedTextField(
        value = title,
        onValueChange = { value ->
            title = value.replace("\n", "").take(MAX_TITLE)
            model.change { it.copy(title = title) }
        },
        label = { Text("題") },
        singleLine = true,
        supportingText = { Text("${title.length} / $MAX_TITLE") },
        shape = RoundedCornerShape(14.dp),
        modifier = Modifier.fillMaxWidth(),
    )
    Choice(Privacy.entries, settings.privacy, { choice -> model.change { it.copy(privacy = choice) } }, label = ::privacyText)
    Text("子ども向けの内容ですか", style = MaterialTheme.typography.bodyMedium)
    Choice(listOf(false, true), settings.madeForKids, { choice -> model.change { it.copy(madeForKids = choice) } }) { if (it) "子ども向け" else "子ども向けではない" }
    PrimaryButton("決める", enabled = title.isNotBlank() && settings.madeForKids != null, onClick = onClose, modifier = Modifier.fillMaxWidth())
}

/** 場面の切り替え。配信中も1回で替わる。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ScenePanel(model: AppViewModel, onClose: () -> Unit) {
    val scenes by model.scenes.collectAsStateWithLifecycle()
    val same = scenes.scenes.filter { it.orientation == scenes.active.orientation }
    BottomPanel("場面", onClose) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            same.forEach { scene ->
                ChoiceChip(scene.name, selected = scene.id == scenes.activeSceneId, onClick = { model.selectScene(scene.id) })
            }
        }
        if (model.isOn(Feature.DUAL_CAMERA)) {
            val together = model.capabilities.frontAndBackTogether
            SwitchRow(
                "前後のカメラを同時に映す",
                checked = together && scenes.active.pip?.visible == true,
                onChange = { on -> model.changeScenes { it.withScene(it.active.withPip(on)) } },
                enabled = together,
                description = if (together) null else "この端末では使えません。「切替」で前と後ろを入れ替えられます",
                horizontalPadding = 0.dp,
            )
        }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            SecondaryButton("編集", icon = AppIcons.Edit, modifier = Modifier.weight(1f), onClick = {
                onClose()
                model.edit(scenes.activeSceneId)
            })
            SecondaryButton("一覧", icon = AppIcons.Dashboard, modifier = Modifier.weight(1f), onClick = {
                onClose()
                model.open(Screen.Scenes)
            })
        }
    }
}

/** 美肌と色（F-05）。動かしているあいだも、映像にそのまま出る。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun EffectsPanel(model: AppViewModel, settings: AppSettings, onClose: () -> Unit) {
    val remote by model.remote.collectAsStateWithLifecycle()
    var effects by remember { mutableStateOf(settings.effects) }
    fun show(next: EffectSettings, save: Boolean) {
        effects = next
        if (save) model.setEffects(next) else model.controller.showEffects(next)
    }
    BottomPanel("補正", onClose) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            ChoiceChip("なし", selected = effects.isNeutral, onClick = { show(EffectSettings(), save = true) })
            remote.presets.forEach { preset ->
                ChoiceChip(preset.name, selected = effects.preset == preset.name, onClick = { show(preset.effects.copy(preset = preset.name), save = true) })
            }
        }
        val done = { model.setEffects(effects) }
        LabeledSlider("美肌", effects.smoothing, { show(effects.copy(smoothing = it, preset = null), save = false) }, onFinished = done)
        SignedSlider("明るさ", effects.brightness, { show(effects.copy(brightness = it, preset = null), save = false) }, done)
        SignedSlider("くっきり", effects.contrast, { show(effects.copy(contrast = it, preset = null), save = false) }, done)
        SignedSlider("鮮やかさ", effects.saturation, { show(effects.copy(saturation = it, preset = null), save = false) }, done)
        SignedSlider("色のあたたかさ", effects.warmth, { show(effects.copy(warmth = it, preset = null), save = false) }, done)
    }
}

/** 真ん中が 0 のつまみ。真ん中の近くでは 0 に吸い付け、「切ったつもりで切れていない」を防ぐ。 */
@Composable
private fun SignedSlider(label: String, value: Float, onChange: (Float) -> Unit, onFinished: () -> Unit) {
    val shown = Math.round(value * 100)
    LabeledSlider(
        label,
        value,
        { onChange(if (kotlin.math.abs(it) < 0.04f) 0f else it) },
        range = -1f..1f,
        valueText = if (shown > 0) "+$shown" else "$shown",
        onFinished = onFinished,
    )
}

/** カメラの細かい操作・録画・BGM。 */
@Composable
fun MorePanel(model: AppViewModel, settings: AppSettings, status: LiveStatus, onClose: () -> Unit) {
    val scenes by model.scenes.collectAsStateWithLifecycle()
    val camera = remember(scenes) { model.controller.activeCamera() }
    BottomPanel("ほか", onClose) {
        if (status.stage == Stage.LIVE && model.isOn(Feature.RECORDING)) {
            val recording = status.recording as? RecordingState.On
            SwitchRow(
                "録画",
                checked = recording != null,
                onChange = { model.controller.toggleRecording() },
                description = recording?.let { "${sizeText(it.bytes)}・残り 約${durationText(it.remainingSec * 1_000)}" } ?: "この端末に保存します",
                horizontalPadding = 0.dp,
            )
        }
        if (camera?.hasTorch == true) {
            SwitchRow("ライト", checked = status.camera.torch, onChange = model.controller::setTorch, horizontalPadding = 0.dp)
        } else if (scenes.active.camera?.facing == CameraFacing.FRONT) {
            SwitchRow("ライト", checked = false, onChange = { }, enabled = false, description = "背面のカメラで使えます", horizontalPadding = 0.dp)
        }
        if (camera != null && camera.minExposureEv < camera.maxExposureEv) {
            LabeledSlider(
                "カメラの明るさ",
                status.camera.exposureEv,
                { model.controller.setExposure(if (kotlin.math.abs(it) < 0.1f) 0f else it) },
                range = camera.minExposureEv..camera.maxExposureEv,
                valueText = if (abs(status.camera.exposureEv) < 0.05f) "0" else "%+.1f".format(Locale.ROOT, status.camera.exposureEv),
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
        if (model.isOn(Feature.BGM)) BgmSection(model, settings)
        CaptionsRow(model)
        ConnectButtons(model, onClose)
        if (status.stage == Stage.LIVE && status.broadcast != null) {
            SwitchRow(
                "映像にコメントを重ねる",
                checked = settings.showComments,
                onChange = { on -> model.change { it.copy(showComments = on) } },
                description = "この画面だけです。配信には出ません",
                horizontalPadding = 0.dp,
            )
            SecondaryButton("コメントの一覧", icon = AppIcons.Chat, modifier = Modifier.fillMaxWidth(), onClick = {
                onClose()
                model.open(Screen.Comments)
            })
        }
    }
}

/** BGM（F-08）。 */
@Composable
fun BgmSection(model: AppViewModel, settings: AppSettings) {
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> uri?.let(model::chooseBgm) }
    val bgm = settings.bgm
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Icon(AppIcons.MusicNote, contentDescription = null, tint = Palette.TextMuted, modifier = Modifier.size(22.dp))
        Column(Modifier.weight(1f)) {
            Text("BGM", style = MaterialTheme.typography.bodyLarge)
            Text(bgm?.title ?: "流していません", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        SecondaryButton(if (bgm == null) "曲を選ぶ" else "替える", onClick = { picker.launch(arrayOf("audio/*")) })
    }
    if (bgm == null) return
    var volume by remember(bgm.uri) { mutableFloatStateOf(bgm.volume) }
    LabeledSlider("BGM の音量", volume, { volume = it }, onFinished = { model.change { s -> s.copy(bgm = s.bgm?.copy(volume = volume)) } })
    SwitchRow("くり返す", bgm.loop, { on -> model.change { s -> s.copy(bgm = s.bgm?.copy(loop = on)) } }, horizontalPadding = 0.dp)
    SwitchRow("話しているあいだは小さくする", bgm.duckWhileSpeaking, { on -> model.change { s -> s.copy(bgm = s.bgm?.copy(duckWhileSpeaking = on)) } }, horizontalPadding = 0.dp)
    SecondaryButton("BGM を止める", onClick = { model.change { it.copy(bgm = null) } }, modifier = Modifier.fillMaxWidth())
}

/** 配信の状態の数字。 */
@Composable
fun StatusPanel(status: LiveStatus, device: DeviceState, onClose: () -> Unit) {
    BottomPanel("配信の状態", onClose) {
        val quality = status.quality
        if (quality != null) {
            val limits = quality.limits
            Fact(
                "画質",
                "${resolutionText(quality.resolution)}・${quality.fps}コマ",
                note = when {
                    QualityLimit.THERMAL in limits -> "本体の熱に合わせて下げています。冷めると戻ります。"
                    QualityLimit.NETWORK in limits -> "回線に合わせて下げています。空くと戻ります。"
                    else -> null
                },
            )
        }
        Fact("送っている量", speedText(status.sentKbps), note = (status.publish as? PublishState.Live)?.reconnects?.takeIf { it > 0 }?.let { "この配信でつなぎ直した回数 $it" })
        device.batteryC?.let { Fact("本体の温度", temperatureText(it)) }
        device.batteryPercent?.let { Fact("電池", "$it%", note = if (device.charging == true) "充電しています" else null) }
        (status.recording as? RecordingState.On)?.let {
            Fact("録画", sizeText(it.bytes), note = "あと約${durationText(it.remainingSec * 1_000)}撮れます")
        }
    }
}

@Composable
private fun Fact(label: String, value: String, note: String? = null) {
    Column {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(label, style = MaterialTheme.typography.bodyLarge, color = Palette.TextMuted, modifier = Modifier.weight(1f))
            Text(value, style = MaterialTheme.typography.titleMedium.tabular)
        }
        if (note != null) Text(note, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
    }
}

/** 配信中に、題と公開範囲を変える・URL を渡す。 */
@Composable
fun BroadcastPanel(model: AppViewModel, status: LiveStatus, onClose: () -> Unit) {
    val broadcast = status.broadcast ?: return
    val context = LocalContext.current
    var title by rememberSaveable(broadcast.id) { mutableStateOf(broadcast.title) }
    var privacy by rememberSaveable(broadcast.id) { mutableStateOf(broadcast.privacy) }
    BottomPanel("題と公開範囲", onClose) {
        OutlinedTextField(
            value = title,
            onValueChange = { title = it.replace("\n", "").take(MAX_TITLE) },
            label = { Text("題") },
            singleLine = true,
            shape = RoundedCornerShape(14.dp),
            modifier = Modifier.fillMaxWidth(),
        )
        Choice(Privacy.entries, privacy, { privacy = it }, label = ::privacyText)
        PrimaryButton(
            "変える",
            enabled = title.isNotBlank() && (title != broadcast.title || privacy != broadcast.privacy),
            onClick = {
                model.controller.updateBroadcast(title.trim(), privacy)
                onClose()
            },
            modifier = Modifier.fillMaxWidth(),
        )
        SecondaryButton("視聴 URL を送る", icon = AppIcons.Share, onClick = { context.shareText(broadcast.watchUrl) }, modifier = Modifier.fillMaxWidth())
    }
}

/** 縦横の名前。 */
fun orientationText(orientation: Orientation): String = if (orientation == Orientation.PORTRAIT) "縦" else "横"

