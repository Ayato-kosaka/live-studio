package app.livecaster.ui

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.compose.LifecycleStartEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.live.Stage
import app.livecaster.ui.icons.AppIcons
import kotlinx.coroutines.delay

@Composable
fun AppRoot(model: AppViewModel) {
    val status by model.status.collectAsStateWithLifecycle()
    var allowed by remember { mutableStateOf(model.graph.device.hasCameraAndMicrophone()) }
    val consented by model.consented.collectAsStateWithLifecycle()

    LifecycleStartEffect(allowed, consented) {
        // 端末の設定から許可して戻ったときも、ここで分かる。
        allowed = model.graph.device.hasCameraAndMicrophone()
        model.graph.visible.value = true
        // リモコンにしているあいだは、手元のカメラを開かない。
        if (allowed && consented == true && model.screen != Screen.CompanionRemote) model.controller.openPreview()
        onStopOrDispose {
            model.graph.visible.value = false
            model.controller.closePreview()
        }
    }
    LaunchedEffect(status.finishedRecapId) {
        status.finishedRecapId?.let {
            model.home()
            model.open(Screen.RecapDetail(it))
            model.controller.recapShown()
        }
    }

    Box(Modifier.fillMaxSize().background(Palette.Background)) {
        val now = model.screen
        if (consented != true && now !is Screen.Legal) {
            val settings by model.settings.collectAsStateWithLifecycle()
            if (consented == false) ConsentScreen(model, agreedVersion = settings?.consentVersion ?: 0)
        } else when (val screen = now) {
            Screen.Home -> when {
                !allowed -> PermissionScreen(onChanged = { allowed = model.graph.device.hasCameraAndMicrophone() })
                status.stage == Stage.PREPARING -> PrepareScreen(model, status)
                else -> LiveScreen(model, status)
            }
            Screen.Comments -> CommentsScreen(model, status)
            Screen.Restrictions -> RestrictionsScreen(model, status)
            Screen.BroadcastSetup -> BroadcastSetupScreen(model)
            Screen.Planned -> PlannedScreen(model)
            Screen.Scenes -> ScenesScreen(model)
            is Screen.SceneEditor -> SceneEditorScreen(model)
            Screen.Library -> LibraryScreen(model)
            Screen.Settings -> SettingsScreen(model, status)
            Screen.Notices -> NoticesScreen(model)
            Screen.SendFeedback -> FeedbackScreen(model)
            Screen.Recaps -> RecapsScreen(model)
            is Screen.RecapDetail -> RecapScreen(model, screen.id)
            Screen.Licenses -> LicensesScreen(model)
            is Screen.Legal -> LegalScreen(model, screen.document)
            Screen.Revoke -> RevokeScreen(model)
            Screen.ExternalCamera -> ExternalCameraScreen(model)
            Screen.ScreenShare -> ScreenShareScreen(model, status)
            Screen.Companion -> CompanionScreen(model)
            Screen.CompanionRemote -> CompanionRemoteScreen(model)
        }
        Message(model, Modifier.align(Alignment.TopCenter))
    }
}

@Composable
private fun Message(model: AppViewModel, modifier: Modifier) {
    val message by model.message.collectAsStateWithLifecycle()
    val text = message ?: return
    LaunchedEffect(text) {
        delay(4_000)
        model.messageShown()
    }
    // 親指の届く下側の操作を隠さないように上に出し、重なったところも押せるように、触るのは受けない。
    Text(
        text,
        style = MaterialTheme.typography.bodyMedium,
        color = Palette.Background,
        modifier = modifier
            .safeDrawingPadding()
            .padding(horizontal = 20.dp, vertical = 60.dp)
            .background(Palette.Text, RoundedCornerShape(14.dp))
            .padding(horizontal = 18.dp, vertical = 12.dp)
            .semantics { liveRegion = LiveRegionMode.Polite },
    )
}

/** 無いと配信できない許可。通知は、断られても配信できる。 */
private val NEEDED = setOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO)

/** カメラとマイクが使えるようになるまで出す。 */
@Composable
fun PermissionScreen(onChanged: () -> Unit) {
    val context = LocalContext.current
    var refused by rememberSaveable { mutableStateOf(false) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { result ->
        val activity = context.findActivity()
        // 2回断ると OS は尋ねる画面を出さなくなるので、端末の設定へ案内する。
        refused = result.any { (name, granted) ->
            !granted && name in NEEDED && activity?.shouldShowRequestPermissionRationale(name) == false
        }
        onChanged()
    }
    Box(Modifier.fillMaxSize().safeDrawingPadding(), contentAlignment = Alignment.Center) {
        Column(Modifier.widthIn(max = 480.dp).fillMaxSize().padding(horizontal = 24.dp, vertical = 16.dp)) {
            Column(
                verticalArrangement = Arrangement.spacedBy(22.dp, Alignment.CenterVertically),
                modifier = Modifier.weight(1f).verticalScroll(rememberScrollState()),
            ) {
                Text("配信に使うものを\n許可してください", style = MaterialTheme.typography.headlineMedium, modifier = Modifier.semantics { heading() })
                PermissionRow(AppIcons.Videocam, "カメラ", "配信を始めると、映した映像を YouTube へ送ります。画面を消しても、ほかのアプリを開いても、配信を終えるまで続きます")
                PermissionRow(AppIcons.Mic, "マイク", "声とまわりの音を、映像と一緒に YouTube へ送ります")
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    PermissionRow(AppIcons.Notifications, "通知", "配信中であることと、止まったことを知らせます")
                }
                if (refused) NoticeBar("端末の設定で「権限」を開き、カメラとマイクを許可してください。", tone = NoticeTone.INFO)
            }
            Spacer(Modifier.height(16.dp))
            PrimaryButton(
                text = if (refused) "端末の設定を開く" else "許可する",
                onClick = {
                    if (refused) {
                        context.startActivity(
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)),
                        )
                    } else {
                        launcher.launch(
                            buildList {
                                add(Manifest.permission.CAMERA)
                                add(Manifest.permission.RECORD_AUDIO)
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) add(Manifest.permission.POST_NOTIFICATIONS)
                            }.toTypedArray(),
                        )
                    }
                },
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

@Composable
private fun PermissionRow(icon: ImageVector, title: String, body: String) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        Box(Modifier.size(48.dp).background(Palette.SurfaceHigh, RoundedCornerShape(16.dp)), contentAlignment = Alignment.Center) {
            Icon(icon, contentDescription = null, tint = Palette.Accent)
        }
        Column {
            Text(title, style = MaterialTheme.typography.titleMedium)
            Text(body, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
        }
    }
}

tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

/** 他のアプリで開く。開けるアプリが無ければ false。 */
fun Context.openLink(url: String): Boolean = try {
    startActivity(Intent(Intent.ACTION_VIEW, url.toUri()))
    true
} catch (_: android.content.ActivityNotFoundException) {
    false
}

fun Context.shareText(text: String) {
    startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), "共有"))
}
