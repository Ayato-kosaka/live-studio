package app.livecaster.ui

import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTapGestures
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
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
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
import app.livecaster.media.FocusPoint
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

/** 映像の上での指の操作。[onTap] は、配信の画の中の割合で場所を渡す。 */
class StageTouch(val onZoom: (Float) -> Unit, val onTap: (x: Float, y: Float) -> Unit)

/**
 * 映像と操作の並べ方。準備と配信中で同じ場所に置き、始めたときに画面が動かないようにする。
 *
 * 映像は、配信に出る範囲の全部を切らずに見せる。[fill] なら、空いている場所いっぱいに広げ、はみ出した端は見せない。
 * [over] は映像とぴったり同じ場所に重ねる。[overlay] は空いている場所の全部に重ねる。
 *縦持ちでは上に寄せ、残りの下の帯に操作を置く（親指の届くところ）。
 * 横持ちでは左に寄せ、右の帯に置く。
 */
@Composable
fun StageLayout(
    engine: LiveEngine,
    orientation: Orientation,
    showPreview: Boolean,
    touch: StageTouch?,
    focus: FocusPoint?,
    fill: Boolean,
    overlay: @Composable BoxScope.(sideways: Boolean) -> Unit,
    controls: @Composable (sideways: Boolean) -> Unit,
    over: @Composable BoxScope.() -> Unit = { },
) {
    BoxWithConstraints(Modifier.fillMaxSize().background(Color.Black)) {
        val sideways = maxWidth > maxHeight
        val ratio = if (orientation == Orientation.PORTRAIT) 9f / 16f else 16f / 9f
        val insets = if (sideways) WindowInsets.safeDrawing else WindowInsets.safeDrawing.union(WindowInsets.displayCutout)
        val video: @Composable (Modifier) -> Unit = { modifier ->
            Box(modifier, contentAlignment = if (sideways) Alignment.Center else Alignment.TopCenter) {
                if (showPreview) {
                    val frame = if (fill) {
                        Modifier.fillMaxSize()
                    } else {
                        Modifier.aspectRatio(ratio, matchHeightConstraintsFirst = sideways == (orientation == Orientation.LANDSCAPE) && sideways)
                    }
                    BoxWithConstraints(frame.clip(RoundedCornerShape(12.dp)), contentAlignment = Alignment.Center) {
                        val width = if (fill) maxOf(maxWidth, maxHeight * ratio) else maxWidth
                        Video(engine, touch, focus, over, Modifier.requiredSize(width, width / ratio))
                    }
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

@Composable
private fun Video(engine: LiveEngine, touch: StageTouch?, focus: FocusPoint?, over: @Composable BoxScope.() -> Unit, modifier: Modifier) {
    val current by rememberUpdatedState(touch)
    BoxWithConstraints(
        modifier
            .pointerInput(Unit) { detectTransformGestures { _, _, change, _ -> if (change != 1f) current?.onZoom(change) } }
            .pointerInput(Unit) { detectTapGestures { at -> current?.onTap(at.x / size.width, at.y / size.height) } },
    ) {
        LocalPreview.current(engine, Modifier.fillMaxSize())
        if (focus != null) {
            // 固定しているあいだ、どこに合わせたかを出しておく。
            Box(
                Modifier
                    .offset(maxWidth * focus.x - FOCUS_MARK / 2, maxHeight * focus.y - FOCUS_MARK / 2)
                    .size(FOCUS_MARK)
                    .border(2.dp, Palette.Warning, RoundedCornerShape(10.dp)),
            )
        }
        over()
    }
}

private val FOCUS_MARK = 64.dp
