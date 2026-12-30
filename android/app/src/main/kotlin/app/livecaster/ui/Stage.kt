package app.livecaster.ui

import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import app.livecaster.core.scene.Orientation
import app.livecaster.media.LiveEngine

/** プレビューの描き手。画面の試験では、カメラの代わりの絵に差し替える。 */
val LocalPreview = staticCompositionLocalOf<@Composable (LiveEngine, Modifier) -> Unit> {
    { engine, modifier -> EnginePreview(engine, modifier) }
}

@Composable
private fun EnginePreview(engine: LiveEngine, modifier: Modifier) {
    AndroidView(
        modifier = modifier,
        factory = { context ->
            SurfaceView(context).apply {
                holder.addCallback(
                    object : SurfaceHolder.Callback {
                        override fun surfaceCreated(holder: SurfaceHolder) = Unit

                        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) =
                            engine.attachPreview(holder.surface, width, height)

                        override fun surfaceDestroyed(holder: SurfaceHolder) = engine.detachPreview(holder.surface)
                    },
                )
            }
        },
    )
}

/**
 * 映像と操作の並べ方。準備と配信中で同じ場所に置き、始めたときに画面が動かないようにする。
 *
 * 映像は、配信に出る範囲の全部を切らずに見せる。縦持ちでは上に寄せ、残りの下の帯に操作を置く（親指の届くところ）。
 * 横持ちでは左に寄せ、右の帯に置く。
 */
@Composable
fun StageLayout(
    engine: LiveEngine,
    orientation: Orientation,
    showPreview: Boolean,
    onZoom: (Float) -> Unit,
    overlay: @Composable BoxScope.(sideways: Boolean) -> Unit,
    controls: @Composable (sideways: Boolean) -> Unit,
) {
    BoxWithConstraints(Modifier.fillMaxSize().background(Color.Black)) {
        val sideways = maxWidth > maxHeight
        val ratio = if (orientation == Orientation.PORTRAIT) 9f / 16f else 16f / 9f
        val insets = if (sideways) WindowInsets.safeDrawing else WindowInsets.safeDrawing.union(WindowInsets.displayCutout)
        val video: @Composable (Modifier) -> Unit = { modifier ->
            Box(modifier, contentAlignment = if (sideways) Alignment.Center else Alignment.TopCenter) {
                val zoom by rememberUpdatedState(onZoom)
                if (showPreview) {
                    LocalPreview.current(
                        engine,
                        Modifier
                            .aspectRatio(ratio, matchHeightConstraintsFirst = sideways == (orientation == Orientation.LANDSCAPE) && sideways)
                            .clip(RoundedCornerShape(12.dp))
                            .pointerInput(Unit) { detectTransformGestures { _, _, change, _ -> if (change != 1f) zoom(change) } },
                    )
                }
                Box(Modifier.fillMaxSize()) { overlay(sideways) }
            }
        }
        if (sideways) {
            Row(Modifier.fillMaxSize().windowInsetsPadding(insets)) {
                video(Modifier.weight(1f).fillMaxHeight())
                Box(Modifier.fillMaxHeight(), contentAlignment = Alignment.CenterEnd) { controls(true) }
            }
        } else {
            Column(Modifier.fillMaxSize().windowInsetsPadding(insets)) {
                video(Modifier.weight(1f).fillMaxWidth())
                Box(Modifier.fillMaxWidth()) { controls(false) }
            }
        }
    }
}
