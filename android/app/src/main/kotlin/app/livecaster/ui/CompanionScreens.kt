package app.livecaster.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.companion.CompanionClient
import app.livecaster.core.companion.CompanionCommand
import app.livecaster.core.companion.CompanionStatus
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.scene.ReactionKind
import app.livecaster.input.CompanionRemoteState.Phase
import app.livecaster.input.RemoteProblem
import app.livecaster.ui.icons.AppIcons
import java.util.Locale

/** リモコンで操作される側（F-19）。相手に伝えるアドレスと合言葉。 */
@Composable
fun CompanionScreen(model: AppViewModel) {
    val desk = model.graph.companion
    val state by desk.state.collectAsStateWithLifecycle()
    HideWhileSharing(model)
    Page("リモコン", model::back) {
        Column(
            verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 8.dp),
        ) {
            SwitchRow(
                "別の端末から操作できるようにする",
                state.on,
                desk::turn,
                description = "同じ Wi-Fi の端末でこのアプリを開き、設定の「リモコンとして使う」からつなぎます",
                horizontalPadding = 0.dp,
            )
            if (state.on) {
                LocalNetworkPermission(model) {
                    val code = state.code
                    val address = state.address
                    when {
                        address == null -> NoticeBar("Wi-Fi につないでください。", icon = AppIcons.WifiOff)
                        code != null -> {
                            Value("アドレス", address)
                            Value("合言葉", code.code.chunked(4).joinToString(" "))
                            val left = (code.expiresAtMs - rememberNow(model.graph.parts.clock)).coerceAtLeast(0)
                            Text("あと ${clockText(left)}。1台つなぐと使い終わります", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
                        }
                        else -> {
                            if (state.blocked) NoticeBar("間違った合言葉が続いたので、無効にしました。")
                            SecondaryButton(if (state.remotes.isEmpty()) "合言葉を出す" else "もう1台つなぐ", icon = AppIcons.Add, modifier = Modifier.fillMaxWidth(), onClick = desk::renewCode)
                        }
                    }
                }
                if (state.remotes.isEmpty()) {
                    ConnectionLine(connected = false, text = "つないでいる端末はありません")
                } else {
                    state.remotes.forEach { ConnectionLine(connected = true, text = it) }
                    SecondaryButton("全部切る", modifier = Modifier.fillMaxWidth(), contentColor = MaterialTheme.colorScheme.error, onClick = desk::disconnectAll)
                }
            }
        }
    }
}

@Composable
private fun Value(label: String, value: String) {
    Column {
        Text(label, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
        Text(value, style = MaterialTheme.typography.headlineMedium.tabular)
    }
}

/** この端末を、別の端末のリモコンにする（F-19）。 */
@Composable
fun CompanionRemoteScreen(model: AppViewModel) {
    val remote = model.graph.companionRemote
    val state by remote.state.collectAsStateWithLifecycle()
    val status = state.status
    // 手元のカメラは要らない。開いたままだと、電池と熱を使う。
    DisposableEffect(Unit) {
        model.controller.closePreview()
        onDispose {
            remote.disconnect()
            if (model.graph.visible.value && model.graph.device.hasCameraAndMicrophone()) model.controller.openPreview()
        }
    }
    Page("リモコン", model::back) {
        Column(Modifier.fillMaxSize()) {
            // どこまで送っていても見えるように、動かない所に置く。
            if (state.phase == Phase.RECONNECTING) {
                NoticeBar("つなぎ直しています。", icon = AppIcons.WifiOff, modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp))
            }
            Column(
                verticalArrangement = Arrangement.spacedBy(16.dp),
                modifier = Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 8.dp),
            ) {
                if (status == null) {
                    LocalNetworkPermission(model) { ConnectForm(state.phase, state.problem, remote::connect) }
                } else {
                    RemoteControls(status, enabled = state.phase == Phase.CONNECTED, send = remote::send)
                    SecondaryButton("リモコンをやめる", modifier = Modifier.fillMaxWidth(), onClick = remote::disconnect)
                }
            }
        }
    }
}

@Composable
private fun ConnectForm(phase: Phase, problem: RemoteProblem?, connect: (String, Int, String) -> Unit) {
    var address by rememberSaveable { mutableStateOf("") }
    var code by rememberSaveable { mutableStateOf("") }
    val target = CompanionClient.parseAddress(address)
    val normalized = CompanionClient.normalizeCode(code)
    Text("配信する端末の「ほか」から「リモコン」を開き、出てきたものを入れます。", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
    if (problem != null) {
        NoticeBar(
            when (problem) {
                RemoteProblem.NOT_FOUND -> "見つかりません。同じ Wi-Fi か、アドレスが合っているかを確かめてください。"
                RemoteProblem.CODE -> "合言葉が違うか、期限が切れています。新しい合言葉を出してください。"
                RemoteProblem.FULL -> "つなげる台数がいっぱいです。"
                RemoteProblem.VERSION -> "アプリの版が合いません。両方の端末で新しくしてください。"
                RemoteProblem.ENDED -> "配信する端末の側で切られました。"
            },
        )
    }
    OutlinedTextField(
        address,
        { address = it.take(21) },
        label = { Text("アドレス") },
        placeholder = { Text("192.168.1.20") },
        singleLine = true,
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false),
        shape = RoundedCornerShape(14.dp),
        modifier = Modifier.fillMaxWidth(),
    )
    OutlinedTextField(
        code,
        { code = it.take(12) },
        label = { Text("合言葉") },
        singleLine = true,
        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, keyboardType = KeyboardType.Password, autoCorrectEnabled = false),
        shape = RoundedCornerShape(14.dp),
        modifier = Modifier.fillMaxWidth(),
    )
    PrimaryButton(
        if (phase == Phase.CONNECTING) "つないでいます" else "つなぐ",
        enabled = phase == Phase.OFF && target != null && normalized != null,
        onClick = { if (target != null && normalized != null) connect(target.first, target.second, normalized) },
        modifier = Modifier.fillMaxWidth(),
    )
}

/** 様子と操作。押した結果は、相手から戻った様子で見せる。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RemoteControls(status: CompanionStatus, enabled: Boolean, send: (CompanionCommand) -> Unit) {
    var ending by rememberSaveable { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(
                when {
                    !status.live -> "準備中"
                    status.reconnecting -> "つなぎ直し中"
                    else -> "配信中"
                },
                style = MaterialTheme.typography.titleMedium,
                color = if (status.live && !status.reconnecting) Palette.Live else Palette.Warning,
            )
            if (status.live) {
                Text(
                    clockText(status.elapsedMs),
                    style = MaterialTheme.typography.titleMedium.tabular.copy(fontWeight = FontWeight.Bold),
                    modifier = Modifier.semantics { contentDescription = "配信を始めてから ${durationText(status.elapsedMs)}" },
                )
            }
        }
        Text(
            listOfNotNull(
                status.viewers?.let { "YouTube で見ている人 ${countText(it)}人" },
                if (status.live) speedText(status.sentKbps) else null,
                status.batteryPercent?.let { "電池 $it%" },
                if (status.thermalLevel >= ThermalLevel.HOT) "本体が熱い" else null,
            ).joinToString("・"),
            style = MaterialTheme.typography.bodyMedium,
            color = Palette.TextMuted,
        )
    }
    Row {
        ToolButton(
            if (status.micMuted) AppIcons.MicOff else AppIcons.Mic,
            if (status.micMuted) "消音中" else "マイク",
            onClick = { send(CompanionCommand.MicMuted(!status.micMuted)) },
            alert = status.micMuted,
            enabled = enabled,
            state = if (status.micMuted) "切" else "入",
            modifier = Modifier.weight(1f),
        )
        ToolButton(AppIcons.Cameraswitch, if (status.frontCamera) "前" else "後ろ", onClick = { send(CompanionCommand.FrontCamera(!status.frontCamera)) }, enabled = enabled, state = "カメラ", modifier = Modifier.weight(1f))
        ToolButton(
            if (status.torch) AppIcons.FlashlightOn else AppIcons.FlashlightOff,
            "ライト",
            onClick = { send(CompanionCommand.Torch(!status.torch)) },
            active = status.torch,
            enabled = enabled && !status.frontCamera,
            state = if (status.torch) "入" else "切",
            modifier = Modifier.weight(1f),
        )
        ToolButton(
            AppIcons.FiberManualRecord,
            if (status.recording) "録画中" else "録画",
            onClick = { send(CompanionCommand.Record(!status.recording)) },
            alert = status.recording,
            enabled = enabled && status.live,
            state = if (status.recording) "入" else "切",
            modifier = Modifier.weight(1f),
        )
    }
    SwitchRow("カメラを隠す", status.cameraOff, { send(CompanionCommand.CameraOff(it)) }, enabled = enabled, horizontalPadding = 0.dp)
    if (status.scenes.size > 1) {
        Heading("場面")
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            status.scenes.forEach { ChoiceChip(it.name, selected = it.id == status.activeSceneId, onClick = { if (enabled) send(CompanionCommand.SwitchScene(it.id)) }) }
        }
    }
    val maxZoom = minOf(status.maxZoom, 10f)
    if (status.minZoom < maxZoom) {
        RemoteSlider("ズーム", status.zoom, status.minZoom..maxZoom, enabled, { "%.1fx".format(Locale.ROOT, it) }) { send(CompanionCommand.Zoom(it)) }
    }
    RemoteSlider("カメラの明るさ", status.exposureEv, -2f..2f, enabled, { "%+.1f".format(Locale.ROOT, it) }) { send(CompanionCommand.Exposure(it)) }
    // 0 まで下げても、上げ直せるように残す。
    var music by rememberSaveable { mutableStateOf(false) }
    if (status.bgmVolume > 0f) music = true
    if (music) {
        RemoteSlider("BGM の音量", status.bgmVolume, 0f..1f, enabled, { "${Math.round(it * 100)}" }) { send(CompanionCommand.BgmVolume(it)) }
    }
    if (status.layers.isNotEmpty()) {
        Heading("この場面に出すもの")
        status.layers.forEach { layer ->
            SwitchRow(layer.name, layer.visible, { send(CompanionCommand.ShowLayer(layer.id, it)) }, enabled = enabled, horizontalPadding = 0.dp)
        }
    }
    if (status.live) {
        Heading("演出")
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            ReactionKind.entries.forEach { ChoiceChip(reactionText(it), selected = false, onClick = { if (enabled) send(CompanionCommand.React(it)) }) }
        }
    }
    if (status.commentPinned) {
        SecondaryButton("コメントの固定を外す", icon = AppIcons.PushPin, enabled = enabled, modifier = Modifier.fillMaxWidth(), onClick = { send(CompanionCommand.UnpinComment) })
    }
    if (status.live) {
        PrimaryButton("配信を終える", color = Palette.Live, enabled = enabled, modifier = Modifier.fillMaxWidth(), onClick = { ending = true })
    }
    if (ending) {
        ConfirmDialog("配信を終えますか", confirm = "終える", onConfirm = { send(CompanionCommand.EndLive) }, onDismiss = { ending = false })
    }
}

@Composable
private fun Heading(text: String) = Text(text, style = MaterialTheme.typography.labelLarge, color = Palette.Accent)

/** 動かしているあいだは手元の値を見せ、離したら相手の値に戻す。 */
@Composable
private fun RemoteSlider(label: String, value: Float, range: ClosedFloatingPointRange<Float>, enabled: Boolean, text: (Float) -> String, send: (Float) -> Unit) {
    var shown by remember { mutableFloatStateOf(value) }
    var dragging by remember { mutableStateOf(false) }
    LaunchedEffect(value, dragging) { if (!dragging) shown = value }
    LabeledSlider(
        label,
        shown.coerceIn(range),
        {
            dragging = true
            shown = it
        },
        range = range,
        enabled = enabled,
        valueText = text(shown),
        onFinished = {
            send(shown)
            dragging = false
        },
    )
}
