package app.livecaster.ui

import android.content.ActivityNotFoundException
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.withResumed
import app.livecaster.core.remote.Feature
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.addLayer
import app.livecaster.core.scene.setLayerVisible
import app.livecaster.input.VideoSource
import app.livecaster.input.screenLayer
import app.livecaster.input.videoSource
import app.livecaster.live.LiveStatus
import app.livecaster.live.Stage
import app.livecaster.media.input.screen.ScreenFeed
import app.livecaster.scene.camera
import app.livecaster.scene.withScene

/** 押すと、画面を映す許可を OS に尋ねる。 */
@Composable
fun rememberScreenConsent(model: AppViewModel): () -> Unit {
    val context = LocalContext.current
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { model.shareScreen(it.resultCode, it.data) }
    return {
        model.screenAsked()
        try {
            launcher.launch(ScreenFeed.permissionIntent(context))
        } catch (_: ActivityNotFoundException) {
            model.say("この端末では使えません")
        }
    }
}

/**
 * 主に映すものを選ぶ（F-20）。背面・前面のカメラか、この端末の画面（ゲームなど）。
 * 画面は OS の決まりで配信中にしか写せないので、始める前に選んだときは待機の絵を出しておき、始めたら [AskForScreen] が許可を尋ねる。
 */
@Composable
fun SourceChoice(model: AppViewModel, status: LiveStatus, modifier: Modifier = Modifier, narrow: Boolean = false) {
    val scenes by model.scenes.collectAsStateWithLifecycle()
    val sharing by model.graph.screenShare.state.collectAsStateWithLifecycle()
    val remote by model.remote.collectAsStateWithLifecycle()
    val consent = rememberScreenConsent(model)
    val facings = model.capabilities.cameras.map { it.facing }.toSet()
    val options = buildList {
        if (CameraFacing.BACK in facings) add(VideoSource.BACK)
        if (CameraFacing.FRONT in facings) add(VideoSource.FRONT)
        if (remote.isOn(Feature.SCREEN_SHARE)) add(VideoSource.SCREEN)
    }
    val now = scenes.active.videoSource
    // 選べるものが1つでも、いまは使えないもの（止められた画面の配信など）を選んでいるなら、戻れるように出す。
    if (options.isEmpty() || (options.size == 1 && now in options)) return
    // 幅が足りないと、名前が途中で折れて読みにくい。
    val short = narrow || LocalDensity.current.fontScale > 1.3f
    Choice(
        options,
        now,
        { source ->
            when (source) {
                VideoSource.BACK -> model.useCamera(CameraFacing.BACK)
                VideoSource.FRONT -> model.useCamera(CameraFacing.FRONT)
                // 許してもらってから場面を替える。断られたら、いまの映像のまま続ける。
                VideoSource.SCREEN -> if (status.stage == Stage.LIVE && !sharing.running) consent() else model.useScreenScene()
            }
        },
        modifier,
    ) {
        when (it) {
            VideoSource.BACK -> if (short) "背面" else "背面カメラ"
            VideoSource.FRONT -> if (short) "前面" else "前面カメラ"
            VideoSource.SCREEN -> if (short) "画面" else "画面・ゲーム"
        }
    }
}

/** 画面を映す場面で配信を始めたら、すぐに許可を尋ねる。 */
@Composable
fun AskForScreen(model: AppViewModel, status: LiveStatus) {
    val scenes by model.scenes.collectAsStateWithLifecycle()
    val sharing by model.graph.screenShare.state.collectAsStateWithLifecycle()
    val remote by model.remote.collectAsStateWithLifecycle()
    val consent = rememberScreenConsent(model)
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val wanted = status.stage == Stage.LIVE && !sharing.running && scenes.active.screenLayer != null && remote.isOn(Feature.SCREEN_SHARE)
    LaunchedEffect(wanted, status.startedAtMs) {
        if (!wanted || !model.mayAskForScreen()) return@LaunchedEffect
        // 裏に回っているときに開こうとしても、OS は何も出さずに捨てる。
        lifecycle.withResumed { consent() }
    }
}

/** 画面の上に重ねるもの。入れると、まだ無いものは決まった所に置く。細かい置き場所は場面の編集で変える。 */
@Composable
fun ScreenOverlays(model: AppViewModel) {
    val scenes by model.scenes.collectAsStateWithLifecycle()
    val remote by model.remote.collectAsStateWithLifecycle()
    val scene = scenes.active

    /** 同じ種類をいくつも置いているときは、1つずつ並べる。まとめて入れると、わざと隠していたものまで配信に出るため。 */
    @Composable
    fun OverlayRow(title: String, description: String?, mine: (Layer) -> Boolean, create: (Scene) -> Layer) {
        val found = scene.layers.filter(mine)
        if (found.isEmpty()) {
            SwitchRow(title, false, { model.changeScenes { all -> all.withScene(all.active.addLayer(create(all.active))) } }, description = description, horizontalPadding = 0.dp)
        }
        found.forEachIndexed { index, layer ->
            SwitchRow(
                if (found.size == 1) title else "$title ${index + 1}",
                layer.visible,
                { on -> model.changeScenes { all -> all.withScene(all.active.setLayerVisible(layer.id, on)) } },
                description = description,
                horizontalPadding = 0.dp,
            )
        }
    }
    Text("配信に重ねるもの", style = MaterialTheme.typography.titleMedium)
    scene.camera?.let { camera -> OverlayRow("カメラの小窓", "顔を隅に映します", { it is Layer.Camera }) { camera } }
    if (remote.isOn(Feature.COMMENT_OVERLAY)) OverlayRow("流れるコメント", null, { it is Layer.Comments }) { NewLayers.comments(it.orientation) }
    OverlayRow("投げ銭とメンバー加入の通知", null, { it is Layer.Alert }) { NewLayers.alert(it.orientation) }
    OverlayRow("時計", null, { it is Layer.Clock }) { NewLayers.clock(it.orientation) }
    if (remote.isOn(Feature.WIDGET)) {
        val widget = scene.layers.firstOrNull { it is Layer.Widget }
        // ウィジェットは URL が要るので、ここでは入切だけにする。足すのは場面の編集で。
        if (widget != null) OverlayRow("ブラウザのウィジェット", null, { it is Layer.Widget }) { widget }
    }
}
