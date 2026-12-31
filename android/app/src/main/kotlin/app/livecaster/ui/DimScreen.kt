package app.livecaster.ui

import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import app.livecaster.device.DeviceState
import app.livecaster.live.LiveStatus
import app.livecaster.media.EngineFailure
import app.livecaster.stream.PublishState
import app.livecaster.ui.icons.AppIcons

/**
 * 省電力表示。画面をほぼ消して、熱と電池を抑える。配信は続く。
 * ポケットの中で触れても何も起きないように、長押しだけで戻る。異常があるときだけ、字の色を変える。
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun DimScreen(model: AppViewModel, status: LiveStatus, device: DeviceState, onWake: () -> Unit) {
    val window = LocalContext.current.findActivity()?.window
    DisposableEffect(window) {
        if (window == null) return@DisposableEffect onDispose { }
        val before = window.attributes.screenBrightness
        val bars = WindowCompat.getInsetsController(window, window.decorView)
        window.attributes = window.attributes.apply { screenBrightness = LOWEST_BRIGHTNESS }
        bars.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        bars.hide(WindowInsetsCompat.Type.systemBars())
        onDispose {
            window.attributes = window.attributes.apply {
                screenBrightness = if (before >= 0) before else WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
            }
            bars.show(WindowInsetsCompat.Type.systemBars())
        }
    }
    BackHandler(onBack = onWake)
    val now = rememberNow(model.graph.parts.clock)
    val minute = now / 60_000
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .combinedClickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                onLongClickLabel = "画面を戻す",
                onLongClick = onWake,
                onClick = { },
            ),
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(14.dp),
            // 有機 EL の焼き付きを避けるため、1分ごとに場所をずらす。
            modifier = Modifier.offset(x = (minute % 5 * 10 - 20).toInt().dp, y = (minute % 7 * 14 - 42).toInt().dp),
        ) {
            val connected = status.publish is PublishState.Live
            val quiet = Color(0xFF7C868E)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Box(Modifier.size(10.dp).background(if (connected) Palette.Live else Palette.Warning, CircleShape))
                Text(
                    status.startedAtMs?.let { clockText(now - it) }.orEmpty(),
                    style = MaterialTheme.typography.headlineMedium.tabular.copy(fontSize = 34.sp),
                    color = Color(0xFFB9C2C9),
                )
            }
            val lines = listOfNotNull(
                if (connected) null else "つなぎ直しています",
                if ((status.problems - setOf(EngineFailure.FEED, EngineFailure.FACE)).isEmpty()) null else "カメラかマイクが止まっています",
                status.heatText(),
            )
            lines.forEach {
                Text(it, style = MaterialTheme.typography.titleMedium, color = Palette.Warning, textAlign = TextAlign.Center, modifier = Modifier.padding(horizontal = 32.dp))
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Icon(
                    if (status.audio.micMuted) AppIcons.MicOff else AppIcons.Mic,
                    contentDescription = if (status.audio.micMuted) "マイクは切れています" else "マイクは入っています",
                    tint = if (status.audio.micMuted) Palette.Live else quiet,
                    modifier = Modifier.size(18.dp),
                )
                val numbers = listOfNotNull(device.batteryC?.let(::temperatureText), device.batteryPercent?.let { "$it%" })
                if (numbers.isNotEmpty()) Text(numbers.joinToString("・"), style = MaterialTheme.typography.bodyLarge.tabular, color = quiet)
            }
            Text("長押しで戻る", style = MaterialTheme.typography.bodyMedium, color = quiet)
        }
    }
}

private const val LOWEST_BRIGHTNESS = 0.01f
