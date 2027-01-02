package app.livecaster.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.profile.SuggestionReason
import app.livecaster.core.remote.Feature
import app.livecaster.core.scene.Orientation
import app.livecaster.core.youtube.AuthState
import app.livecaster.device.DeviceState
import app.livecaster.input.screenLayer
import app.livecaster.live.LiveStatus
import app.livecaster.media.EngineFailure
import app.livecaster.media.EngineState
import app.livecaster.store.AppSettings
import app.livecaster.store.Destination
import app.livecaster.ui.icons.AppIcons

enum class PanelKind { DESTINATION, SCENES, EFFECTS, MORE, STATUS, END, BROADCAST, CAMERA, SOUND, REACTIONS, PUBLIC_CHAT, ADS }

/** 配信前の準備。映りを見ながら、足りないものだけを埋めて始める。 */
@Composable
fun PrepareScreen(model: AppViewModel, status: LiveStatus) {
    val loaded by model.settings.collectAsStateWithLifecycle()
    val settings = loaded ?: return
    val device by model.device.collectAsStateWithLifecycle()
    val hasKey by model.graph.keys.hasKey.collectAsStateWithLifecycle()
    val auth by model.authState.collectAsStateWithLifecycle()
    val account by model.account.collectAsStateWithLifecycle()
    val interrupted by model.interrupted.collectAsStateWithLifecycle()
    val remote by model.remote.collectAsStateWithLifecycle()
    var panel by rememberSaveable { mutableStateOf<PanelKind?>(null) }

    LaunchedEffect(settings.orientation, settings.quality, settings.hevc, settings.keyFrameIntervalSec, settings.delaySec) { model.controller.openPreview() }

    val destination = model.destination(settings)
    val ready = when (destination) {
        Destination.STREAM_KEY -> hasKey
        Destination.ACCOUNT -> auth == AuthState.SIGNED_IN && settings.title.isNotBlank() && settings.madeForKids != null
    }

    Box {
        StageLayout(
            engine = model.graph.parts.engine,
            orientation = settings.orientation,
            showPreview = true,
            touch = StageTouch(model.controller::zoomBy, model.controller::focusAt),
            focus = status.camera.focus.takeUnless { status.cameraOff },
            fill = settings.fillPreview,
            over = { InsetOver(model, status) },
            overlay = { sideways ->
                Row(Modifier.align(Alignment.TopStart).fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    RoundIcon(AppIcons.Settings, "設定", badge = model.hasNews(settings, remote)) { model.open(Screen.Settings) }
                    Spacer(Modifier.weight(1f))
                    DevicePills(device)
                }
                val scenes by model.scenes.collectAsStateWithLifecycle()
                val camera = remember(scenes) { model.controller.activeCamera() }
                Column(
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp),
                ) {
                    // 知らせが長くなっても、倍率のボタンに重ならないように上へ積む。
                    // 画面を映すときのカメラは小窓なので、倍率は指の操作だけにして場所を空ける。
                    if (camera != null && !status.cameraOff && scenes.active.screenLayer == null) ZoomSteps(camera, status.camera.zoom, model.controller::setZoom, Modifier.align(Alignment.End))
                    PrepareNotices(model, settings, status, device)
                    if (!sideways) SourceChoice(model, status)
                    if (!sideways) PrepareTools(model, settings, status, Modifier.fillMaxWidth()) { panel = it }
                }
            },
            controls = { sideways ->
                val modifier = if (sideways) {
                    Modifier.width(264.dp).fillMaxHeight().verticalScroll(rememberScrollState()).padding(start = 14.dp, end = 12.dp, top = 10.dp, bottom = 10.dp)
                } else {
                    Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 12.dp)
                }
                Column(modifier, verticalArrangement = Arrangement.spacedBy(10.dp, if (sideways) Alignment.CenterVertically else Alignment.Top)) {
                    if (sideways) SourceChoice(model, status, narrow = true)
                    if (sideways) PrepareTools(model, settings, status, Modifier.fillMaxWidth()) { panel = it }
                    DestinationSummary(settings, destination, hasKey, auth, account.channel?.title) { panel = PanelKind.DESTINATION }
                    PrimaryButton(
                        text = if (ready) "配信を始める" else "配信先を決める",
                        icon = if (ready) AppIcons.Videocam else null,
                        color = if (ready) Palette.Live else Palette.Accent,
                        onClick = { if (!ready || !model.start()) panel = PanelKind.DESTINATION },
                        modifier = Modifier.fillMaxWidth(),
                    )
                    if (ready && destination == Destination.ACCOUNT) UploadNotice(model, "配信を始める")
                }
            },
        )
        when (panel) {
            PanelKind.DESTINATION -> DestinationPanel(model, settings, onClose = { panel = null })
            PanelKind.SCENES -> ScenePanel(model, status, onClose = { panel = null })
            PanelKind.EFFECTS -> EffectsPanel(model, settings, onClose = { panel = null })
            PanelKind.MORE -> MorePanel(model, settings, status, onClose = { panel = null }, open = { panel = it }, onDraw = null)
            PanelKind.CAMERA -> CameraPanel(model, settings, status, onClose = { panel = null })
            PanelKind.SOUND -> SoundPanel(model, settings, onClose = { panel = null })
            else -> Unit
        }
        val session = interrupted
        if (session != null) {
            ConfirmDialog(
                title = "前の配信が途中で止まっています",
                body = listOf(session.title, "${dateTimeText(session.startedAtEpochMs)} から").filter { it.isNotBlank() }.joinToString("\n"),
                confirm = "続きから配信",
                dismiss = "続けない",
                danger = false,
                onConfirm = model::continueInterrupted,
                onDismiss = model::discardInterrupted,
            )
        }
        status.startFailure?.let { failure ->
            val guidance = failure.guidance()
            ConfirmDialog(
                title = guidance.title,
                body = guidance.body,
                confirm = "配信先を見る",
                dismiss = "閉じる",
                danger = false,
                onConfirm = { panel = PanelKind.DESTINATION },
                onDismiss = model.controller::dismissStartFailure,
            )
        }
    }
    if (!model.isOn(Feature.BEAUTY) && panel == PanelKind.EFFECTS) panel = null
}

@Composable
private fun PrepareTools(model: AppViewModel, settings: AppSettings, status: LiveStatus, modifier: Modifier, open: (PanelKind) -> Unit) {
    val scenes by model.scenes.collectAsStateWithLifecycle()
    val portrait = settings.orientation == Orientation.PORTRAIT
    Row(
        modifier.clip(RoundedCornerShape(20.dp)).background(Palette.Scrim).padding(horizontal = 4.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        ToolButton(
            if (portrait) AppIcons.StayCurrentPortrait else AppIcons.StayCurrentLandscape,
            if (portrait) "縦" else "横",
            onClick = { model.setOrientation(if (portrait) Orientation.LANDSCAPE else Orientation.PORTRAIT) },
            state = "配信の向き",
            modifier = Modifier.weight(1f),
        )
        ToolButton(AppIcons.Dashboard, "場面", onClick = { open(PanelKind.SCENES) }, state = scenes.active.name, modifier = Modifier.weight(1f))
        if (model.isOn(Feature.BEAUTY)) {
            ToolButton(
                AppIcons.FaceRetouchingNatural,
                "補正",
                onClick = { open(PanelKind.EFFECTS) },
                active = !settings.effects.isNeutral,
                state = if (settings.effects.isNeutral) "切" else "入",
                modifier = Modifier.weight(1f),
            )
        }
        ToolButton(
            AppIcons.MoreHoriz,
            "ほか",
            onClick = { open(PanelKind.MORE) },
            state = if (status.camera.torch) "ライトが点いています" else null,
            modifier = Modifier.weight(1f),
        )
    }
}

@Composable
private fun PrepareNotices(model: AppViewModel, settings: AppSettings, status: LiveStatus, device: DeviceState) {
    val suggestion by model.controller.suggestion.collectAsStateWithLifecycle()
    val engine = status.engine
    when {
        engine is EngineState.Failed -> NoticeBar(
            when (engine.cause) {
                EngineFailure.CAMERA, EngineFailure.CAMERA_BUSY -> "カメラを開けません。ほかのアプリを閉じてください。"
                EngineFailure.MICROPHONE -> "マイクを使えません。ほかのアプリを閉じてください。"
                EngineFailure.PERMISSION -> "カメラとマイクを許可してください。"
                EngineFailure.ENCODER, EngineFailure.GPU -> "映像を作れません。解像度を下げてください。"
                EngineFailure.FEED -> "外からの映像が届いていません。"
                EngineFailure.FACE -> FACE_FAILED
            },
            tone = NoticeTone.DANGER,
            action = "もう一度",
            onAction = model.controller::openPreview,
        )
        status.cameraOff -> NoticeBar("カメラを隠しています。", tone = NoticeTone.INFO, icon = AppIcons.VideocamOff, action = "戻す", onAction = { model.controller.setCameraOff(false) })
        EngineFailure.CAMERA_BUSY in status.problems -> NoticeBar("ほかのアプリがカメラを使っています。")
        !device.online -> NoticeBar("回線がつながっていません。", icon = AppIcons.WifiOff)
        device.batteryPercent != null && device.batteryPercent < 20 && device.charging != true ->
            NoticeBar("電池が残り${device.batteryPercent}%です。充電しながらの配信をおすすめします。", icon = AppIcons.BatteryStd)
        else -> {
            val target = suggestion?.config?.target
            val reasons = suggestion?.reasons.orEmpty()
            if (target != null && target != settings.quality && reasons.any { it != SuggestionReason.USAGE }) {
                val why = if (SuggestionReason.HEAT_HISTORY in reasons) "熱くなりにくい" else "途切れにくい"
                NoticeBar(
                    "${why}${qualityText(target)}で始めます。",
                    tone = NoticeTone.INFO,
                    icon = AppIcons.AutoAwesome,
                    action = "設定どおりにする",
                    onAction = model.controller::useOwnSettings,
                )
            }
        }
    }
    insetNotice(status)?.let { InsetNoticeBar(model, it) }
    val scenes by model.scenes.collectAsStateWithLifecycle()
    if (scenes.active.screenLayer != null && model.isOn(Feature.SCREEN_SHARE)) {
        NoticeBar(
            "始めると、画面を映す許可を尋ねます。",
            tone = NoticeTone.INFO,
            icon = AppIcons.StayCurrentPortrait,
            action = "設定",
            onAction = { model.open(Screen.ScreenShare) },
        )
    }
    if (EngineFailure.FACE in status.problems) NoticeBar(FACE_FAILED, icon = AppIcons.FaceRetouchingNatural)
}

/** どこへ・どの名前で配信するか。 */
@Composable
private fun DestinationSummary(settings: AppSettings, destination: Destination, hasKey: Boolean, auth: AuthState, channel: String?, onClick: () -> Unit) {
    val (title, detail) = when {
        destination == Destination.STREAM_KEY && hasKey -> "配信キーで配信" to "題と公開範囲は YouTube で決めます"
        destination == Destination.STREAM_KEY -> "配信先がまだありません" to "YouTube の配信キーを入れます"
        auth == AuthState.SIGNED_OUT -> "配信先がまだありません" to "YouTube にログインします"
        auth != AuthState.SIGNED_IN -> "ログインが切れています" to "もう一度ログインしてください"
        settings.title.isBlank() -> "題がまだありません" to privacyText(settings.privacy)
        else -> settings.title to listOfNotNull(channel, privacyText(settings.privacy)).joinToString("・")
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .clickable(role = Role.Button, onClickLabel = "配信先を変える", onClick = onClick)
            .heightIn(min = 48.dp)
            .padding(horizontal = 6.dp, vertical = 4.dp),
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(detail, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        Icon(AppIcons.Edit, contentDescription = null, tint = Palette.TextMuted, modifier = Modifier.padding(start = 10.dp).size(20.dp))
    }
}

@Composable
fun RoundIcon(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    label: String,
    modifier: Modifier = Modifier,
    badge: Boolean = false,
    onClick: () -> Unit,
) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier.size(48.dp).clip(CircleShape).background(Palette.Scrim).clickable(role = Role.Button, onClick = onClick),
    ) {
        Icon(icon, contentDescription = if (badge) "$label（新しいお知らせがあります）" else label, tint = Palette.Text)
        if (badge) Box(Modifier.align(Alignment.TopEnd).padding(9.dp).size(9.dp).background(Palette.Live, CircleShape))
    }
}

/** 回線・温度・電池。測れないものは出さない。 */
@Composable
fun DevicePills(device: DeviceState) {
    Pill(
        Modifier.semantics(mergeDescendants = true) {
            contentDescription = listOfNotNull(
                if (device.online) null else "圏外",
                device.batteryC?.let { "本体 ${temperatureText(it)}" },
                device.batteryPercent?.let { "電池 $it%" },
            ).joinToString("、")
        },
    ) {
        Icon(
            when {
                !device.online -> AppIcons.WifiOff
                device.network == app.livecaster.core.profile.NetworkKind.CELLULAR -> AppIcons.SignalCellularAlt
                else -> AppIcons.Wifi
            },
            contentDescription = null,
            tint = if (device.online) Palette.Text else Palette.Warning,
            modifier = Modifier.size(16.dp),
        )
        device.batteryC?.let {
            Icon(AppIcons.Thermostat, contentDescription = null, tint = if (it >= HOT_C) Palette.Warning else Palette.Text, modifier = Modifier.size(16.dp))
            Text(temperatureText(it), style = MaterialTheme.typography.labelMedium.tabular)
        }
        device.batteryPercent?.let {
            Icon(
                if (device.charging == true) AppIcons.BatteryChargingFull else AppIcons.BatteryStd,
                contentDescription = null,
                tint = if (it < 20 && device.charging != true) Palette.Warning else Palette.Text,
                modifier = Modifier.size(16.dp),
            )
            Text("$it%", style = MaterialTheme.typography.labelMedium.tabular)
        }
    }
}

/** 持って熱いと感じ始めるあたり。 */
const val HOT_C = 40f
