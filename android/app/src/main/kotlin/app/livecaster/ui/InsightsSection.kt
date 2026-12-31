package app.livecaster.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.horizontalDrag
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.livecaster.core.metrics.InsightPoint
import app.livecaster.core.metrics.MoneyTotal
import app.livecaster.core.metrics.SessionInsights
import java.text.NumberFormat
import java.util.Currency
import java.util.Locale

/** 配信の移り変わり（F-34）。視聴者数とコメントは単位が違うので、1枚に重ねない。 */
@Composable
fun InsightsSection(insights: SessionInsights, durationMs: Long) {
    if (insights.viewers.size > 1) {
        ChartCard("見ている人", insights.viewers, insights.stepMs, durationMs, unit = "人", bars = false)
    }
    if (insights.chat.size > 1) {
        val (stepMs, bars) = remember(insights) { grouped(insights.chat, insights.stepMs) }
        ChartCard("コメント（${durationText(stepMs)}ごと）", bars, stepMs, durationMs, unit = "件", bars = true)
    }
    if (insights.chatPeaks.isNotEmpty()) {
        Card("盛り上がったところ") {
            insights.chatPeaks.forEach { Line("${clockText(it.atMs)} ごろ", "1分に${countText(it.value)}件") }
        }
    }
    if (insights.money.isNotEmpty() || insights.newMembers > 0 || insights.giftedMembers > 0 || insights.jewels > 0) {
        Card("投げ銭・加入") {
            insights.money.forEach { Line("スーパーチャット（${it.count}件）", it.text()) }
            if (insights.newMembers > 0) Line("新しいメンバー", "${insights.newMembers}人")
            if (insights.giftedMembers > 0) Line("贈られたメンバーシップ", "${insights.giftedMembers}人")
            if (insights.jewels > 0) Line("ギフト", "${countText(insights.jewels)} Jewels")
            Text("このアプリで受け取った分です。YouTube の収益の額とは違います。", style = MaterialTheme.typography.labelMedium, color = Palette.TextMuted)
        }
    }
}

/** いまの配信で受け取った合計。途中で落ちて続けたときは、落ちる前の分も入る。 */
@Composable
internal fun SupportTotals(totals: SessionInsights, modifier: Modifier = Modifier) {
    val parts = totals.money.map { it.text() } + listOfNotNull(
        totals.newMembers.takeIf { it > 0 }?.let { "新しいメンバー ${it}人" },
        totals.giftedMembers.takeIf { it > 0 }?.let { "贈られたメンバーシップ ${it}人" },
        totals.jewels.takeIf { it > 0 }?.let { "${countText(it)} Jewels" },
    )
    if (parts.isNotEmpty()) Text("この配信の合計　${parts.joinToString("・")}", style = MaterialTheme.typography.bodyMedium.tabular, color = Palette.TextMuted, modifier = modifier)
}

/** 棒が細くなりすぎないように、いくつかの区切りをまとめて足す。 */
internal fun grouped(points: List<InsightPoint>, stepMs: Long): Pair<Long, List<InsightPoint>> {
    val slots = points.last().atMs / stepMs + 1
    val each = (slots + MAX_BARS - 1) / MAX_BARS
    val wide = stepMs * each
    return wide to points.groupBy { it.atMs / wide }.map { (index, group) -> InsightPoint(index * wide, group.sumOf { it.value }) }
}

private const val MAX_BARS = 40

/** 通貨の決まりどおりの桁で書く。知らない通貨は、記号の代わりに符号を付ける。 */
internal fun MoneyTotal.text(locale: Locale = Locale.JAPAN): String {
    val value = micros / 1_000_000.0
    return try {
        NumberFormat.getCurrencyInstance(locale).apply {
            val unit = Currency.getInstance(this@text.currency)
            currency = unit
            minimumFractionDigits = unit.defaultFractionDigits.coerceAtLeast(0)
            maximumFractionDigits = unit.defaultFractionDigits.coerceAtLeast(0)
        }.format(value)
    } catch (_: IllegalArgumentException) {
        "%,.2f %s".format(Locale.ROOT, value, currency)
    }
}

@Composable
private fun Card(title: String, content: @Composable () -> Unit) {
    Column(
        Modifier.fillMaxWidth().background(Palette.Surface, RoundedCornerShape(20.dp)).padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(title, style = MaterialTheme.typography.titleMedium)
        content()
    }
}

@Composable
private fun Line(label: String, value: String) {
    Row(Modifier.semantics(mergeDescendants = true) { }) {
        Text(label, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted, modifier = Modifier.weight(1f).padding(end = 12.dp))
        Text(value, style = MaterialTheme.typography.bodyMedium.tabular)
    }
}

/** 触った時刻の値を上に出す。離すと、いちばん多かったところに戻る。 */
@Composable
private fun ChartCard(title: String, points: List<InsightPoint>, stepMs: Long, durationMs: Long, unit: String, bars: Boolean) {
    val peak = remember(points) { points.maxBy { it.value } }
    val end = maxOf(durationMs, points.last().atMs + stepMs)
    var touched by remember(points) { mutableStateOf<InsightPoint?>(null) }
    val shown = touched ?: peak
    Card(title) {
        Text(
            "${if (touched == null) "いちばん多いとき " else ""}${countText(shown.value)}$unit（${clockText(shown.atMs)}）",
            style = MaterialTheme.typography.bodyMedium.tabular,
            color = Palette.TextMuted,
        )
        Canvas(
            Modifier
                .fillMaxWidth()
                .height(96.dp)
                .semantics { contentDescription = "${title}の移り変わり。いちばん多いときは${clockText(peak.atMs)}の${countText(peak.value)}$unit" }
                .pointerInput(points, end) {
                    fun at(x: Float) = points.minBy { kotlin.math.abs(it.atMs + stepMs / 2 - x / size.width * end) }
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        touched = at(down.position.x)
                        horizontalDrag(down.id) {
                            touched = at(it.position.x)
                            it.consume()
                        }
                        touched = null
                    }
                },
        ) {
            drawLine(Palette.Outline, Offset(0f, size.height), Offset(size.width, size.height), 1.dp.toPx())
            if (bars) drawBars(points, stepMs, end, peak.value) else drawCurve(points, stepMs, end, peak.value)
            touched?.let {
                val x = (it.atMs + stepMs / 2).toFloat() / end * size.width
                drawLine(Palette.TextMuted, Offset(x, 0f), Offset(x, size.height), 1.dp.toPx())
            }
        }
        Row {
            Text("0:00", style = MaterialTheme.typography.labelMedium.tabular, color = Palette.TextMuted)
            Spacer(Modifier.weight(1f))
            Text(clockText(durationMs), style = MaterialTheme.typography.labelMedium.tabular, color = Palette.TextMuted)
        }
    }
}

/** 値の無い区切り（割り当てを保たせるために読まなかった間など）は、前後を直線でつなぐ。 */
private fun DrawScope.drawCurve(points: List<InsightPoint>, stepMs: Long, end: Long, max: Long) {
    val top = 4.dp.toPx()
    val path = Path()
    points.forEachIndexed { index, point ->
        val x = (point.atMs + stepMs / 2).toFloat() / end * size.width
        val y = size.height - point.value.toFloat() / max.coerceAtLeast(1) * (size.height - top)
        if (index == 0) path.moveTo(x, y) else path.lineTo(x, y)
    }
    drawPath(path, Palette.Accent, style = Stroke(2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
}

private fun DrawScope.drawBars(points: List<InsightPoint>, stepMs: Long, end: Long, max: Long) {
    val slot = stepMs.toFloat() / end * size.width
    val width = (slot - 2.dp.toPx()).coerceIn(1f, 24.dp.toPx())
    val corner = CornerRadius(minOf(4.dp.toPx(), width / 2))
    points.forEach { point ->
        val height = (point.value.toFloat() / max.coerceAtLeast(1) * size.height).coerceAtLeast(1f)
        val x = (point.atMs + stepMs / 2).toFloat() / end * size.width - width / 2
        drawRoundRect(Palette.Accent, Offset(x, size.height - height), Size(width, height), corner)
    }
}
