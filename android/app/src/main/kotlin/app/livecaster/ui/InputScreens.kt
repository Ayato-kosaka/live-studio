package app.livecaster.ui

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PersistableBundle
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.remote.Feature
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.addLayer
import app.livecaster.core.scene.setLayerVisible
import app.livecaster.input.ExternalCamera
import app.livecaster.input.FloatingControls
import app.livecaster.input.LocalNetworks
import app.livecaster.input.SpeechSupport
import app.livecaster.input.captions
import app.livecaster.input.screenLayer
import app.livecaster.input.showsFeed
import app.livecaster.input.withCaptions
import app.livecaster.live.LiveStatus
import app.livecaster.live.Stage
import app.livecaster.media.input.screen.ScreenFeed
import app.livecaster.scene.withScene
import app.livecaster.store.AppSettings
import app.livecaster.stream.receive.ReceiveProblem
import app.livecaster.ui.icons.AppIcons
import kotlinx.coroutines.delay

/** ほかの機器とつなぐ画面への入口。止めてあるものは出さない。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ConnectButtons(model: AppViewModel, onClose: () -> Unit) {
    val remote by model.remote.collectAsStateWithLifecycle()
    FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (remote.isOn(Feature.EXTERNAL_CAMERA)) {
            SecondaryButton("外部カメラ", icon = AppIcons.Videocam, onClick = {
                onClose()
                model.open(Screen.ExternalCamera)
            })
        }
        if (remote.isOn(Feature.SCREEN_SHARE)) {
            SecondaryButton("画面の配信", icon = AppIcons.StayCurrentPortrait, onClick = {
                onClose()
                model.open(Screen.ScreenShare)
            })
        }
        if (remote.isOn(Feature.COMPANION)) {
            SecondaryButton("リモコン", icon = AppIcons.Tune, onClick = {
                onClose()
                model.open(Screen.Companion)
            })
        }
    }
}

/** 「音」の操作と同じ値を動かす。 */
@Composable
private fun FeedVolume(model: AppViewModel, settings: AppSettings, source: FeedSource, label: String) {
    var volume by remember(settings.sound) { mutableFloatStateOf(settings.sound.feed(source)) }
    Volume(label, volume, {
        volume = it
        model.controller.showSound(settings.sound.withFeed(source, it))
    }, onFinished = { model.changeSound { it.withFeed(source, volume) } })
}

/** 話した言葉の字幕（F-21）。使えない端末では何も出さない。 */
@Composable
fun CaptionsRow(model: AppViewModel) {
    val remote by model.remote.collectAsStateWithLifecycle()
    if (!remote.isOn(Feature.CAPTIONS)) return
    val captions = model.graph.captions
    val state by captions.state.collectAsStateWithLifecycle()
    val scenes by model.scenes.collectAsStateWithLifecycle()
    LaunchedEffect(state.support) {
        captions.check()
        while (state.support == SpeechSupport.DOWNLOADING) {
            delay(5_000)
            captions.check()
        }
    }
    when (state.support) {
        SpeechSupport.UNKNOWN, SpeechSupport.NONE -> Unit
        SpeechSupport.DOWNLOADABLE -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.weight(1f)) {
                Text("字幕", style = MaterialTheme.typography.bodyLarge)
                Text("日本語のデータを入れると使えます", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
            }
            SecondaryButton("入れる", onClick = captions::download)
        }
        SpeechSupport.DOWNLOADING -> SwitchRow("字幕", checked = false, onChange = { }, enabled = false, description = "日本語のデータを入れています", horizontalPadding = 0.dp)
        SpeechSupport.READY -> {
            SwitchRow(
                "字幕",
                checked = scenes.active.captions?.visible == true,
                onChange = { on ->
                    if (on && state.failed) captions.retry()
                    model.changeScenes { it.withScene(it.active.withCaptions(on)) }
                },
                description = when {
                    state.failed -> "聞き取れなくなったので止めました。入れ直すと、もう一度試します"
                    state.cooling -> "本体が熱いので休んでいます"
                    else -> "話した言葉を、いまの場面に出します"
                },
                horizontalPadding = 0.dp,
            )
        }
    }
}

/** この端末の画面の配信（F-20）。 */
@Composable
fun ScreenShareScreen(model: AppViewModel, status: LiveStatus) {
    val context = LocalContext.current
    val loaded by model.settings.collectAsStateWithLifecycle()
    val settings = loaded ?: return
    val state by model.graph.screenShare.state.collectAsStateWithLifecycle()
    val scenes by model.scenes.collectAsStateWithLifecycle()
    val consent = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { model.shareScreen(it.resultCode, it.data) }
    var floats by remember { mutableStateOf(FloatingControls.allowed(context)) }
    LifecycleResumeEffect(Unit) {
        floats = FloatingControls.allowed(context)
        onPauseOrDispose { }
    }
    Page("画面の配信", model::back) {
        Column(
            verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 8.dp),
        ) {
            if (state.running) {
                ConnectionLine(!state.hidden, if (state.hidden) "待機の絵を出しています" else "画面を映しています")
                SwitchRow("画面を隠す", state.hidden, model.graph.screenShare::hide, description = "待機の絵に替え、端末の音も止めます", horizontalPadding = 0.dp)
            } else {
                NoticeBar("通知や開いた画面も、そのまま配信に映ります。")
                SwitchRow("端末の音も入れる", settings.screenAudio, { on -> model.change { it.copy(screenAudio = on) } }, description = "録音を断っているアプリの音は入りません", horizontalPadding = 0.dp)
                if (status.stage == Stage.LIVE) {
                    PrimaryButton("画面を映す", icon = AppIcons.StayCurrentPortrait, modifier = Modifier.fillMaxWidth(), onClick = {
                        try {
                            consent.launch(ScreenFeed.permissionIntent(context))
                        } catch (_: ActivityNotFoundException) {
                            model.say("この端末では使えません")
                        }
                    })
                } else {
                    Text("画面は、配信を始めてから映せます。先に待機の絵で始められます。", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
                    PrimaryButton("待機の絵を用意する", enabled = scenes.active.screenLayer == null, modifier = Modifier.fillMaxWidth(), onClick = {
                        model.useScreenScene()
                    })
                }
            }
            if (settings.screenAudio) {
                FeedVolume(model, settings, FeedSource.SCREEN, "端末の音の音量")
            }
            if (scenes.active.screenLayer != null) {
                SecondaryButton("待機の絵と小窓を変える", icon = AppIcons.Edit, modifier = Modifier.fillMaxWidth(), onClick = { model.edit(scenes.activeSceneId) })
            }
            SwitchRow(
                "ほかのアプリの上に操作ボタンを出す",
                floats,
                { context.startActivity(FloatingControls.permissionIntent(context)) },
                description = "消音と画面を隠すボタンです。配信にも映ります",
                horizontalPadding = 0.dp,
            )
            if (state.running) {
                SecondaryButton("画面の配信をやめる", modifier = Modifier.fillMaxWidth(), contentColor = MaterialTheme.colorScheme.error, onClick = model.graph.screenShare::stop)
            }
        }
    }
}

/** 外部カメラ（F-17）。相手の機器に打ち込むものと、つながったかどうか。 */
@Composable
fun ExternalCameraScreen(model: AppViewModel) {
    val loaded by model.settings.collectAsStateWithLifecycle()
    val settings = loaded ?: return
    val state by model.graph.externalCamera.state.collectAsStateWithLifecycle()
    val scenes by model.scenes.collectAsStateWithLifecycle()
    val shown = scenes.active.showsFeed(FeedSource.EXTERNAL_CAMERA)
    Page("外部カメラ", model::back) {
        Column(
            verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 8.dp),
        ) {
            SwitchRow(
                "外部カメラを使う",
                settings.externalCamera,
                model::setExternalCamera,
                description = "同じ Wi-Fi の機器から、映像と音を受けます",
                horizontalPadding = 0.dp,
            )
            if (!settings.externalCamera) return@Column
            val address = state.address
            LocalNetworkPermission(model) {
                when {
                    !state.listening -> NoticeBar("準備しています。", tone = NoticeTone.INFO)
                    address == null -> NoticeBar("Wi-Fi につないでください。", icon = AppIcons.WifiOff)
                    else -> {
                        Text("相手の機器の RTMP の設定に、この2つを入れます。", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
                        CopyRow("アドレス（URL）", address)
                        CopyRow("合言葉（ストリームキー）", settings.externalCameraKey, secret = true)
                        ConnectionLine(state.connected, if (state.connected) "つながっています" else "相手の機器を待っています")
                    }
                }
                when (state.problem) {
                    ReceiveProblem.CODEC -> NoticeBar("この映像は使えません。相手の機器で H.264 を選んでください。")
                    ReceiveProblem.TOO_LARGE -> NoticeBar("映像が大きすぎます。相手の機器で 1080p 以下を選んでください。")
                    null -> Unit
                }
                if (!shown) {
                    PrimaryButton("いまの場面に入れる", icon = AppIcons.Add, modifier = Modifier.fillMaxWidth(), onClick = {
                        model.changeScenes { all ->
                            val scene = all.active
                            val hidden = scene.layers.firstOrNull { it is Layer.Feed && it.source == FeedSource.EXTERNAL_CAMERA }
                            all.withScene(if (hidden == null) scene.addLayer(NewLayers.externalCamera(scene.orientation)) else scene.setLayerVisible(hidden.id, true))
                        }
                    })
                }
                FeedVolume(model, settings, FeedSource.EXTERNAL_CAMERA, "外部カメラの音量")
                SecondaryButton("合言葉を新しくする", modifier = Modifier.fillMaxWidth(), onClick = {
                    model.change { it.copy(externalCameraKey = ExternalCamera.newKey()) }
                })
            }
        }
    }
}

/** 映像の枠への収め方。 */
@Composable
internal fun FeedControls(layer: Layer.Feed, onFinished: () -> Unit, edit: (String?, (Layer.Feed) -> Layer.Feed) -> Unit) {
    SwitchRow("枠いっぱいに広げる", layer.fill, { on -> edit(null) { it.copy(fill = on) } }, description = "はみ出す分は切れます", horizontalPadding = 0.dp)
    LabeledSlider("角の丸み", layer.cornerRadius, { value -> edit("corner") { it.copy(cornerRadius = value) } }, onFinished = onFinished)
}

@Composable
internal fun ConnectionLine(connected: Boolean, text: String) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Icon(if (connected) AppIcons.Check else AppIcons.HourglassEmpty, contentDescription = null, tint = if (connected) Palette.Good else Palette.TextMuted)
        Text(text, style = MaterialTheme.typography.bodyLarge)
    }
}

@Composable
private fun CopyRow(label: String, value: String, secret: Boolean = false) {
    val context = LocalContext.current
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(label, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
            Text(value, style = MaterialTheme.typography.titleMedium.tabular)
        }
        IconButton(onClick = { context.copyText(label, value, secret) }) { Icon(AppIcons.ContentCopy, contentDescription = "${label}を写す") }
    }
}

/** [secret] なら、写したときに OS が出す確かめの表示に中身を出さない。 */
private fun Context.copyText(label: String, value: String, secret: Boolean) {
    val clip = ClipData.newPlainText(label, value)
    if (secret && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        clip.description.extras = PersistableBundle().apply { putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true) }
    }
    getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
}

/** 同じ回線の機器とつなぐ許可（Android 17 から）があるときだけ [content] を出し、無ければ許可を求める。 */
@Composable
internal fun LocalNetworkPermission(model: AppViewModel, content: @Composable () -> Unit) {
    val context = LocalContext.current
    var allowed by remember { mutableStateOf(model.graph.network.allowed()) }
    var refused by rememberSaveable { mutableStateOf(false) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        allowed = granted
        // 2回断ると、OS は尋ねる画面を出さなくなる。
        refused = !granted && LocalNetworks.permission?.let { context.findActivity()?.shouldShowRequestPermissionRationale(it) } == false
        if (granted) model.graph.onLocalNetworkAllowed()
    }
    LifecycleResumeEffect(Unit) {
        val before = allowed
        allowed = model.graph.network.allowed()
        if (allowed && !before) model.graph.onLocalNetworkAllowed()
        onPauseOrDispose { }
    }
    if (allowed) {
        content()
        return
    }
    NoticeBar(
        "近くの機器とつなぐ許可が要ります。",
        tone = NoticeTone.INFO,
        action = if (refused) "設定を開く" else "許可する",
        onAction = {
            if (refused) {
                context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)))
            } else {
                LocalNetworks.permission?.let(launcher::launch)
            }
        },
    )
}
