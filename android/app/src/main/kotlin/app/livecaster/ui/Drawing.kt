package app.livecaster.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.livecaster.core.scene.SceneCodec
import app.livecaster.core.scene.Stroke
import app.livecaster.ui.icons.AppIcons
import kotlin.math.hypot
import kotlin.math.roundToInt

/** 描く道具の選び。 */
class DrawTools(color: String = COLORS[3].first, width: Float = WIDTHS[1].first) {
    var color: String by mutableStateOf(color)
    var width: Float by mutableFloatStateOf(width)

    companion object {
        val WIDTHS = listOf(0.006f to "細い", 0.012f to "ふつう", 0.03f to "太い")
    }
}

/**
 * 指で線を描く面（F-23）。1本描き終えるたびに [onDone] を呼ぶ。描いた線はすぐここに出し、映像の側の描き直しを待たない。
 */
@Composable
fun DrawSurface(strokes: List<Stroke>, tools: DrawTools, onDone: (Stroke) -> Unit, modifier: Modifier = Modifier) {
    val points = remember { mutableStateListOf<Float>() }
    val done by rememberUpdatedState(onDone)
    Canvas(
        modifier
            .semantics { contentDescription = "指で描くところ" }
            .pointerInput(Unit) {
                awaitEachGesture {
                    fun add(at: Offset) {
                        val x = rounded(at.x / size.width)
                        val y = rounded(at.y / size.height)
                        val moved = points.isEmpty() || hypot(x - points[points.size - 2], y - points[points.size - 1]) >= MIN_STEP
                        if (moved && points.size / 2 < MAX_POINTS) {
                            points += x
                            points += y
                        }
                    }
                    points.clear()
                    val down = awaitFirstDown()
                    down.consume()
                    add(down.position)
                    while (true) {
                        val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                        change.historical.forEach { add(it.position) }
                        add(change.position)
                        change.consume()
                        if (!change.pressed) break
                    }
                    // 押しただけでも、点として残す。
                    if (points.size == 2) points += listOf(points[0] + MIN_STEP, points[1])
                    if (points.size >= 4) done(Stroke(points.toList(), tools.color, tools.width))
                    points.clear()
                }
            },
    ) {
        strokes.forEach { draw(it) }
        if (points.size >= 4) draw(Stroke(points.toList(), tools.color, tools.width))
    }
}

/** 保存する字の長さを抑える。1080p で 0.2 画素に当たる。 */
private fun rounded(value: Float) = (value.coerceIn(0f, 1f) * 10_000).roundToInt() / 10_000f

private const val MIN_STEP = 0.003f
private const val MAX_POINTS = 1_000

fun DrawScope.draw(stroke: Stroke) {
    if (stroke.points.size < 4) return
    val path = Path().apply {
        moveTo(stroke.points[0] * size.width, stroke.points[1] * size.height)
        for (i in 2 until stroke.points.size - 1 step 2) lineTo(stroke.points[i] * size.width, stroke.points[i + 1] * size.height)
    }
    drawPath(
        path,
        argb(stroke.color),
        style = androidx.compose.ui.graphics.drawscope.Stroke(stroke.width * minOf(size.width, size.height), cap = StrokeCap.Round, join = StrokeJoin.Round),
    )
}

/** もう1本足せるか。場面の保存の決まりと同じ上限。 */
fun List<Stroke>.canAdd(stroke: Stroke): Boolean =
    size < SceneCodec.MAX_STROKES && sumOf { it.points.size / 2 } + stroke.points.size / 2 <= SceneCodec.MAX_STROKE_POINTS

/** 色・太さ・1つ戻す・全部消す。 */
@Composable
fun DrawToolbar(tools: DrawTools, strokes: List<Stroke>, onChange: (List<Stroke>) -> Unit, onDone: () -> Unit, modifier: Modifier = Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth()) {
            COLORS.forEach { (color, name) -> Swatch("線の色 $name", on = color == tools.color, color = argb(color)) { tools.color = color } }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween, modifier = Modifier.fillMaxWidth()) {
            DrawTools.WIDTHS.forEach { (width, name) ->
                val on = width == tools.width
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .size(44.dp)
                        .clip(CircleShape)
                        .clickable(role = Role.RadioButton) { tools.width = width }
                        .then(if (on) Modifier.border(2.dp, Palette.Accent, CircleShape) else Modifier)
                        .semantics {
                            contentDescription = "線の太さ $name"
                            selected = on
                        },
                ) { Box(Modifier.size((width * 700).dp).background(Palette.Text, CircleShape)) }
            }
            ToolButton(AppIcons.Undo, "1つ戻す", onClick = { onChange(strokes.dropLast(1)) }, enabled = strokes.isNotEmpty())
            ToolButton(AppIcons.Delete, "全部消す", onClick = { onChange(emptyList()) }, enabled = strokes.isNotEmpty())
        }
        PrimaryButton("描き終える", onClick = onDone, modifier = Modifier.fillMaxWidth())
    }
}

/** 画面を回しても、選んだ道具を保つ。 */
@Composable
fun rememberDrawTools(): DrawTools = rememberSaveable(
    saver = listSaver(save = { listOf(it.color, it.width) }, restore = { DrawTools(it[0] as String, it[1] as Float) }),
) { DrawTools() }
