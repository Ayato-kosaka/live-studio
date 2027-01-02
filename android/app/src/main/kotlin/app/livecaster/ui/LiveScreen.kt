package app.livecaster.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.Clock
import app.livecaster.core.chat.ChatConnection
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityLimit
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.remote.Feature
import app.livecaster.core.youtube.BroadcastStatus
import app.livecaster.device.DeviceState
import app.livecaster.input.screenLayer
import app.livecaster.live.HeatCut
import app.livecaster.live.LiveStatus
import app.livecaster.live.Stage
import app.livecaster.media.CameraCapabilities
import app.livecaster.media.EngineFailure
import app.livecaster.media.EngineState
import app.livecaster.media.RecordingFailure
import app.livecaster.media.RecordingState
import app.livecaster.stream.PublishState
import app.livecaster.ui.icons.AppIcons
import app.livecaster.ui.icons.StudioIcons
import kotlinx.coroutines.delay

/** 1秒ごとに進む、いまの時刻（単調時計）。 */
@Composable
fun rememberNow(clock: Clock): Long {
    val now by produceState(clock.monotonicMs(), clock) {
        while (true) {
            value = clock.monotonicMs()
            delay(1_000 - value % 1_000)
        }
    }
    return now
}

/** 配信中。よく使う操作は、下の帯から1回で届く。終了だけは離れた上の隅に置き、もう一度確かめる。 */
@Composable
fun LiveScreen(model: AppViewModel, status: LiveStatus) {
    val loaded by model.settings.collectAsStateWithLifecycle()
    val settings = loaded ?: return
    val device by model.device.collectAsStateWithLifecycle()
    var panel by rememberSaveable { mutableStateOf<PanelKind?>(null) }
    var dimmed by rememberSaveable { mutableStateOf(false) }
    var drawing by rememberSaveable { mutableStateOf(false) }
    val tools = rememberDrawTools()
    var lastTouch by remember { mutableLongStateOf(0L) }
    val live = status.stage == Stage.LIVE

    // 戻るを押しても、配信中のまま画面だけ閉じる・終わる、を起こさない。
    BackHandler { if (drawing) drawing = false else panel = if (live) PanelKind.END else panel }
    LaunchedEffect(settings.dimAfterMinutes, lastTouch, dimmed, live, panel, drawing) {
        if (settings.dimAfterMinutes == 0 || dimmed || !live || panel != null || drawing) return@LaunchedEffect
        delay(settings.dimAfterMinutes * 60_000L)
        dimmed = true
    }

    if (dimmed && live) {
        DimScreen(model, status, device, onWake = { dimmed = false })
        return
    }

    Box(
        Modifier.pointerInput(Unit) {
            awaitPointerEventScope {
                while (true) {
                    awaitPointerEvent(PointerEventPass.Initial)
                    lastTouch = model.graph.parts.clock.monotonicMs() / 10_000
                }
            }
        },
    ) {
        StageLayout(
            engine = model.graph.parts.engine,
            orientation = settings.orientation,
            showPreview = status.quality?.preview != PreviewMode.OFF,
            touch = StageTouch(model.controller::zoomBy, model.controller::focusAt).takeUnless { drawing },
            focus = status.camera.focus.takeUnless { drawing || status.cameraOff },
            // 描いているあいだは、端まで描けるように全体を見せる。
            fill = settings.fillPreview && !drawing,
            over = {
                if (drawing) {
                    DrawSurface(status.drawing, tools, onDone = { stroke ->
                        val strokes = model.controller.status.value.drawing
                        if (strokes.canAdd(stroke)) model.controller.setDrawing(strokes + stroke) else model.say("これ以上は描けません。いくつか消してください")
                    }, Modifier.fillMaxSize())
                } else if (live) {
                    InsetOver(model, status)
                }
            },
            overlay = overlay@{ sideways ->
                if (drawing) return@overlay
                if (status.quality?.preview == PreviewMode.OFF) {
                    Text(
                        "映りの表示を休んでいます。\n配信は続いています。",
                        style = MaterialTheme.typography.bodyMedium,
                        color = Palette.TextMuted,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.align(Alignment.Center),
                    )
                }
                Column(
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.align(Alignment.TopStart).fillMaxWidth().padding(12.dp),
                ) {
                    LiveHeader(model, status, device, onStatus = { panel = PanelKind.STATUS }, onTitle = { panel = PanelKind.BROADCAST }, onEnd = { panel = PanelKind.END })
                    LiveNotices(model, status, device)
                }
                if (live) {
                    Row(
                        verticalAlignment = Alignment.Bottom,
                        modifier = Modifier.align(Alignment.BottomStart).fillMaxWidth().padding(start = 12.dp, end = 12.dp, bottom = 10.dp),
                    ) {
                        Box(Modifier.weight(1f)) {
                            if (status.broadcast == null && status.publicLive == null && model.canReadPublicChat) {
                                Pill(Modifier.heightIn(min = 44.dp), onClick = { panel = PanelKind.PUBLIC_CHAT }) {
                                    Icon(AppIcons.Chat, contentDescription = null, modifier = Modifier.size(16.dp))
                                    Text("コメントを読む", style = MaterialTheme.typography.labelMedium)
                                }
                            }
                            if (settings.showComments && status.chatId != null && model.chat != null && model.isOn(Feature.CHAT)) {
                                CommentOverlay(model, settings.commentScale, Modifier.heightIn(max = if (sideways) 170.dp else 250.dp), onOpen = { model.open(Screen.Comments) })
                            }
                        }
                        val scenes by model.scenes.collectAsStateWithLifecycle()
                        val camera = remember(scenes) { model.controller.activeCamera() }
                        if (camera != null && !status.cameraOff && scenes.active.screenLayer == null) ZoomSteps(camera, status.camera.zoom, model.controller::setZoom, Modifier.padding(start = 10.dp))
                    }
                }
            },
            controls = { sideways ->
                if (drawing && live) {
                    DrawToolbar(
                        tools,
                        status.drawing,
                        model.controller::setDrawing,
                        onDone = { drawing = false },
                        if (sideways) Modifier.width(316.dp).fillMaxHeight().verticalScroll(rememberScrollState()).padding(14.dp) else Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
                    )
                } else {
                    LiveControls(model, status, sideways, onDim = { dimmed = true }, open = { panel = it })
                }
            },
        )
        AskForScreen(model, status)
        if (!live) Progress(status, onCancel = model.controller::cancelStart, onSkipRest = model.controller::skipRest)
        when (panel) {
            PanelKind.SCENES -> ScenePanel(model, status, onClose = { panel = null })
            PanelKind.EFFECTS -> EffectsPanel(model, settings, onClose = { panel = null })
            PanelKind.MORE -> MorePanel(model, settings, status, onClose = { panel = null }, open = { panel = it }, onDraw = {
                panel = null
                drawing = true
            })
            PanelKind.CAMERA -> CameraPanel(model, settings, status, onClose = { panel = null })
            PanelKind.SOUND -> SoundPanel(model, settings, onClose = { panel = null })
            PanelKind.REACTIONS -> ReactionPanel(model.controller::react, onClose = { panel = null })
            PanelKind.ADS -> AdsPanel(model, onClose = { panel = null })
            PanelKind.PUBLIC_CHAT -> PublicChatPanel(model, status, onClose = { panel = null })
            PanelKind.STATUS -> StatusPanel(status, device, onClose = { panel = null })
            PanelKind.BROADCAST -> BroadcastPanel(model, status, onClose = { panel = null })
            PanelKind.END -> EndPanel(model, status, onClose = { panel = null })
            PanelKind.DESTINATION, null -> Unit
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LiveHeader(model: AppViewModel, status: LiveStatus, device: DeviceState, onStatus: () -> Unit, onTitle: () -> Unit, onEnd: () -> Unit) {
    val now = rememberNow(model.graph.parts.clock)
    val connected = status.publish is PublishState.Live
    Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.weight(1f)) {
            val started = status.startedAtMs
            if (started != null) {
                Pill(
                    color = if (connected) Palette.Live else Palette.Warning,
                    modifier = Modifier.semantics(mergeDescendants = true) {
                        contentDescription = "${if (connected) "配信中" else "つなぎ直しています"} ${durationText(now - started)}"
                    },
                ) {
                    val color = if (connected) Color.White else Palette.OnWarning
                    Box(Modifier.size(8.dp).background(color, CircleShape))
                    Text("LIVE", style = MaterialTheme.typography.labelLarge, color = color)
                    Text(clockText(now - started), style = MaterialTheme.typography.labelLarge.tabular, color = color)
                }
            }
            status.viewers?.let {
                Pill(Modifier.semantics(mergeDescendants = true) { contentDescription = "YouTube で見ている人 ${countText(it)}人" }) {
                    Icon(AppIcons.Group, contentDescription = null, modifier = Modifier.size(16.dp))
                    Text(countText(it), style = MaterialTheme.typography.labelLarge.tabular)
                }
            }
            status.likes?.let {
                Pill(Modifier.semantics(mergeDescendants = true) { contentDescription = "YouTube の高評価 ${countText(it)}" }) {
                    Icon(StudioIcons.ThumbUp, contentDescription = null, modifier = Modifier.size(14.dp))
                    Text(countText(it), style = MaterialTheme.typography.labelLarge.tabular)
                }
            }
            if (started != null) {
                val hot = status.quality?.thermalLevel?.let { it >= ThermalLevel.HOT } == true
                Pill(onClick = onStatus, onClickLabel = "配信の状態を見る") {
                    Text(speedText(status.sentKbps), style = MaterialTheme.typography.labelMedium.tabular)
                    device.batteryC?.let {
                        Text(temperatureText(it), style = MaterialTheme.typography.labelMedium.tabular, color = if (hot) Palette.Warning else Palette.Text)
                    }
                    device.batteryPercent?.let { Text("$it%", style = MaterialTheme.typography.labelMedium.tabular) }
                }
            }
            if (status.recording is RecordingState.On) {
                Pill(Modifier.semantics(mergeDescendants = true) { contentDescription = "録画中" }) {
                    Icon(AppIcons.FiberManualRecord, contentDescription = null, tint = Palette.Live, modifier = Modifier.size(14.dp))
                    Text("録画", style = MaterialTheme.typography.labelMedium)
                }
            }
            if (status.broadcast != null) {
                Pill(onClick = onTitle, onClickLabel = "題と公開範囲を変える") {
                    Icon(AppIcons.Edit, contentDescription = null, modifier = Modifier.size(14.dp))
                    Text(
                        status.broadcast.title,
                        style = MaterialTheme.typography.labelMedium,
                        maxLines = 1,
                        overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                        modifier = Modifier.widthIn(max = 150.dp),
                    )
                }
            }
        }
        if (status.stage == Stage.LIVE) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .clip(CircleShape)
                    .background(Palette.Text)
                    .clickable(role = Role.Button, onClickLabel = "配信を終える", onClick = onEnd)
                    .heightIn(min = 48.dp)
                    .padding(horizontal = 20.dp),
            ) {
                Text("終了", style = MaterialTheme.typography.labelLarge, color = Palette.Live)
            }
        }
    }
}

/** いちばん先に知らせることから2つまで。 */
@Composable
private fun LiveNotices(model: AppViewModel, status: LiveStatus, device: DeviceState) {
    if (status.stage != Stage.LIVE) return
    val now = rememberNow(model.graph.parts.clock)
    val chat = model.chat?.state?.collectAsStateWithLifecycle()?.value
    val scene = model.scenes.collectAsStateWithLifecycle().value.active
    val sharing by model.graph.screenShare.state.collectAsStateWithLifecycle()
    val external by model.graph.externalCamera.state.collectAsStateWithLifecycle()
    val consent = rememberScreenConsent(model)
    val activity = LocalContext.current.findActivity()
    val notices = buildList<@Composable () -> Unit> {
        val broadcast = status.broadcast?.status
        if (broadcast == BroadcastStatus.COMPLETE || broadcast == BroadcastStatus.REVOKED) {
            add { NoticeBar("この配信は YouTube で終わっています。", tone = NoticeTone.DANGER, action = "終える", onAction = { model.controller.end(false) }) }
        }
        if (status.engine is EngineState.Failed || status.engine == EngineState.Preparing) {
            add { NoticeBar("映像が止まりました。立て直しています。", tone = NoticeTone.DANGER, icon = AppIcons.VideocamOff) }
        } else if (status.publish !is PublishState.Live) {
            val lost = (status.publish as? PublishState.Reconnecting)?.lostAtMs
            add {
                NoticeBar(
                    "${if (device.online) "YouTube につなぎ直しています" else "圏外です。戻ったら自動でつなぎます"}${lost?.let { "　${clockText(now - it)}" }.orEmpty()}",
                    tone = NoticeTone.DANGER,
                    icon = AppIcons.WifiOff,
                )
            }
        }
        if (scene.screenLayer != null && model.isOn(Feature.SCREEN_SHARE)) {
            if (!sharing.running) {
                val text = if (sharing.interrupted) "画面の配信が止まりました。" else "画面はまだ映っていません。"
                add { NoticeBar(text, tone = if (sharing.interrupted) NoticeTone.WARNING else NoticeTone.INFO, icon = AppIcons.StayCurrentPortrait, action = "映す", onAction = consent) }
            } else if (!sharing.hidden && EngineFailure.FEED in status.problems) {
                add { NoticeBar("選んだアプリが見えていないので、待機の絵を出しています。", tone = NoticeTone.INFO, icon = AppIcons.StayCurrentPortrait) }
            }
        }
        if (EngineFailure.FEED in status.problems && external.listening && !external.connected) {
            add { NoticeBar("外部カメラの映像が届いていません。", icon = AppIcons.VideocamOff, action = "見る", onAction = { model.open(Screen.ExternalCamera) }) }
        }
        status.delay?.firstSendAtMs?.let { at ->
            add { NoticeBar("あと${secondsText(at - now)}で配信に出ます", tone = NoticeTone.INFO, icon = AppIcons.History) }
        }
        status.openingEndsAtMs?.let { end ->
            add { NoticeBar("オープニングを流しています　${clockText(end - now)}", tone = NoticeTone.INFO, action = "本編へ", onAction = model.controller::endOpening) }
        }
        if (status.cameraOff) {
            add { NoticeBar("カメラを隠しています。", tone = NoticeTone.INFO, icon = AppIcons.VideocamOff, action = "戻す", onAction = { model.controller.setCameraOff(false) }) }
        } else if (EngineFailure.CAMERA_BUSY in status.problems || EngineFailure.CAMERA in status.problems) {
            add { NoticeBar("ほかのアプリがカメラを使っています。閉じると映像が戻ります。", icon = AppIcons.VideocamOff) }
        }
        if (status.mutedByCall && !status.micMuted) {
            add { NoticeBar("通話中なので、マイクを切っています。", icon = AppIcons.Call) }
        } else if (EngineFailure.MICROPHONE in status.problems) {
            add { NoticeBar("ほかのアプリがマイクを使っています。声が配信に入っていません。", icon = AppIcons.MicOff) }
        }
        val finished = status.recording as? RecordingState.Finished
        if (finished?.failure != null) {
            add {
                NoticeBar(
                    if (finished.failure == RecordingFailure.NO_SPACE) "空き容量が少なく、録画を止めました。配信は続いています。" else "録画が止まりました。配信は続いています。",
                    icon = AppIcons.SdCard,
                )
            }
        }
        val quality = status.quality
        if (quality != null && status.publish is PublishState.Live) {
            status.heatText()?.let { add { NoticeBar(it, icon = AppIcons.Thermostat) } }
            if (QualityLimit.NETWORK in quality.limits) {
                add { NoticeBar("回線が細いので、画質を下げています。", icon = AppIcons.SignalCellularAlt) }
            }
        }
        if (status.reducedVideo) {
            add { NoticeBar("選んだ画質で始められず、1080p・30コマ・H.264 までに下げています。", tone = NoticeTone.INFO, icon = AppIcons.Info) }
        }
        when (chat?.connection) {
            ChatConnection.QUOTA_EXHAUSTED -> add { NoticeBar("今日はコメントをこれ以上読めません。配信は続いています。", icon = AppIcons.Chat) }
            ChatConnection.AUTH_REQUIRED -> add { NoticeBar("コメントを読めません。配信のあとにログインし直してください。", icon = AppIcons.Chat) }
            // 送信も切れているあいだは、上のつなぎ直しの知らせだけにする。
            else -> if (status.publish is PublishState.Live) status.chatStalledText()?.let { add { NoticeBar(it, tone = NoticeTone.INFO, icon = AppIcons.Chat) } }
        }
        if (status.bgmFailed) {
            add { NoticeBar("BGM の曲を開けません。「ほか」の「音」で選び直してください。", icon = AppIcons.MusicNote) }
        }
        if (status.apiProblem) {
            add { NoticeBar("YouTube に反映できませんでした。", action = "閉じる", onAction = model.controller::dismissApiProblem) }
        }
        status.setupProblems.text()?.let {
            add { NoticeBar("$it。", action = "閉じる", onAction = model.controller::dismissSetupProblems) }
        }
        if (device.batteryPercent != null && device.batteryPercent <= 10 && device.charging != true) {
            add { NoticeBar("電池が残り${device.batteryPercent}%です。充電してください。", icon = AppIcons.BatteryStd) }
        }
        // 次の3つは配信のあいだ出続けることがあるので、ほかの知らせを押しのけないよう最後に置く。
        if (EngineFailure.FACE in status.problems) {
            add { NoticeBar("${FACE_FAILED}配信は続いています。", icon = AppIcons.FaceRetouchingNatural) }
        }
        if (sharing.running && !sharing.hidden && activity != null && EngineFailure.FEED !in status.problems) {
            // 配信は前面サービスが続けるので、このアプリは後ろに回してよい。
            add { NoticeBar("画面を映しています。ゲームを開けます。", tone = NoticeTone.INFO, icon = AppIcons.StayCurrentPortrait, action = "ホームへ", onAction = { activity.moveTaskToBack(true) }) }
        }
        // 熱で写真になったことは、熱の知らせの文に入っている。
        if (HeatCut.INSET !in status.heat) insetNotice(status)?.let { add { InsetNoticeBar(model, it) } }
    }
    notices.take(2).forEach { it() }
}

/** 下の帯。どれも1回で効く。 */
@Composable
private fun LiveControls(model: AppViewModel, status: LiveStatus, sideways: Boolean, onDim: () -> Unit, open: (PanelKind) -> Unit) {
    val live = status.stage == Stage.LIVE
    val buttons: @Composable (Modifier) -> Unit = { modifier ->
        ToolButton(
            if (status.audio.micMuted) AppIcons.MicOff else AppIcons.Mic,
            if (status.audio.micMuted) "消音中" else "マイク",
            onClick = model.controller::toggleMute,
            alert = status.audio.micMuted,
            enabled = live,
            state = if (status.audio.micMuted) "切" else "入",
            modifier = modifier,
        )
        ToolButton(AppIcons.Cameraswitch, "切替", onClick = model.controller::flipCamera, enabled = live, state = "カメラの前後", modifier = modifier)
        ToolButton(AppIcons.Dashboard, "場面", onClick = { open(PanelKind.SCENES) }, enabled = live, modifier = modifier)
        if (model.isOn(Feature.BEAUTY)) {
            ToolButton(AppIcons.FaceRetouchingNatural, "補正", onClick = { open(PanelKind.EFFECTS) }, enabled = live, modifier = modifier)
        }
        ToolButton(AppIcons.DarkMode, "省電力", onClick = onDim, enabled = live, modifier = modifier)
        ToolButton(AppIcons.MoreHoriz, "ほか", onClick = { open(PanelKind.MORE) }, enabled = live, modifier = modifier)
    }
    if (sideways) {
        // 横持ちでは2列。右手の親指が届く幅に収める。
        Column(
            verticalArrangement = Arrangement.Center,
            modifier = Modifier.fillMaxHeight().verticalScroll(rememberScrollState()).padding(start = 12.dp),
        ) {
            @OptIn(ExperimentalLayoutApi::class)
            FlowRow(maxItemsInEachRow = 2, modifier = Modifier.width(148.dp)) { buttons(Modifier.width(74.dp)) }
        }
    } else {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 12.dp)) { buttons(Modifier.weight(1f)) }
    }
}

/** 倍率を1回で選ぶ。細かくは映像を2本の指で広げる。 */
@Composable
fun ZoomSteps(camera: CameraCapabilities, zoom: Float, onZoom: (Float) -> Unit, modifier: Modifier) {
    // 1倍より広いところは、カメラごとに違う。いちばん広いところを出す。
    val steps = listOfNotNull(camera.minZoom.takeIf { it < 0.95f }) + listOf(1f, 2f, 4f).filter { it <= camera.maxZoom }
    if (steps.size < 2) return
    val nearest = steps.lastOrNull { zoom >= it - 0.05f } ?: steps.first()
    Column(modifier.clip(CircleShape).background(Palette.Scrim).padding(3.dp)) {
        steps.reversed().forEach { step ->
            val on = step == nearest
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(44.dp)
                    .clip(CircleShape)
                    .background(if (on) Palette.Text else Color.Transparent)
                    .clickable(role = Role.RadioButton) { onZoom(step) }
                    .semantics { selected = on },
            ) {
                Text(
                    zoomText(if (on) zoom else step),
                    style = MaterialTheme.typography.labelMedium.tabular,
                    color = if (on) Palette.Background else Palette.Text,
                )
            }
        }
    }
}

private fun zoomText(zoom: Float): String {
    val rounded = Math.round(zoom * 10) / 10f
    return if (rounded == rounded.toInt().toFloat()) "${rounded.toInt()}x" else "${rounded}x"
}

/** 始まるまで・終わるまでの間。 */
@Composable
private fun Progress(status: LiveStatus, onCancel: () -> Unit, onSkipRest: () -> Unit) {
    val starting = status.stage == Stage.STARTING
    val waiting = status.publish is PublishState.Reconnecting
    Box(Modifier.fillMaxSize().background(Palette.Scrim), contentAlignment = Alignment.Center) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(18.dp),
            modifier = Modifier.padding(32.dp).semantics { liveRegion = LiveRegionMode.Polite },
        ) {
            CircularProgressIndicator(color = Palette.Accent)
            Text(
                when {
                    status.sendingRest -> "残りを送っています\nあと${secondsText(status.delay?.remainingMs ?: 0)}"
                    !starting -> "配信を終えています"
                    waiting -> "YouTube につながりません。\nつながるまで試しています"
                    else -> "配信を始めています"
                },
                style = MaterialTheme.typography.titleMedium,
                textAlign = TextAlign.Center,
            )
            val button = Modifier.background(Palette.Surface, RoundedCornerShape(16.dp))
            if (starting) SecondaryButton("やめる", onClick = onCancel, modifier = button)
            if (status.sendingRest) SecondaryButton("すぐ終える", onClick = onSkipRest, modifier = button)
        }
    }
}

/** 配信を終えるときの確かめ。 */
@Composable
private fun EndPanel(model: AppViewModel, status: LiveStatus, onClose: () -> Unit) {
    BottomPanel("配信を終えますか", onClose) {
        val now = rememberNow(model.graph.parts.clock)
        status.startedAtMs?.let {
            Text("ここまで ${durationText(now - it)}", style = MaterialTheme.typography.bodyLarge, color = Palette.TextMuted)
        }
        status.broadcast?.let { ActingChannel(model, broadcastTitle = it.title) }
        val rest = status.delay?.remainingMs?.takeIf { it > 0 }
        if (rest != null) {
            Text("まだ配信に出ていない分が、${secondsText(rest)}あります。", style = MaterialTheme.typography.bodyLarge)
        }
        PrimaryButton(
            if (rest == null) "配信を終える" else "残りを送ってから終える",
            color = Palette.Live,
            onClick = {
                onClose()
                model.controller.end(completeBroadcast = true, sendRest = rest != null)
            },
            modifier = Modifier.fillMaxWidth(),
        )
        if (rest != null) {
            SecondaryButton(
                "残りを捨ててすぐ終える",
                onClick = {
                    onClose()
                    model.controller.end(completeBroadcast = true)
                },
                modifier = Modifier.fillMaxWidth(),
            )
        }
        if (status.broadcast != null) {
            SecondaryButton(
                "この端末だけ止める",
                onClick = {
                    onClose()
                    model.controller.end(completeBroadcast = false, sendRest = rest != null)
                },
                modifier = Modifier.fillMaxWidth(),
            )
            Text(
                "配信は残ります。別の端末の「続きから」で、同じ URL のまま続けられます。",
                style = MaterialTheme.typography.bodyMedium,
                color = Palette.TextMuted,
            )
        }
        SecondaryButton("配信を続ける", onClick = onClose, modifier = Modifier.fillMaxWidth())
        Spacer(Modifier.size(2.dp))
    }
}
