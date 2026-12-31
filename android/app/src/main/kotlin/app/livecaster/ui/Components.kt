package app.livecaster.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderState
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.livecaster.ui.icons.AppIcons

/** 画面の主なボタン。1つの画面に1つだけ。 */
@Composable
fun PrimaryButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    color: Color = Palette.Accent,
    contentColor: Color = if (color == Palette.Accent) Palette.OnAccent else Color.White,
    icon: ImageVector? = null,
) {
    Button(
        onClick = onClick,
        modifier = modifier.heightIn(min = 56.dp),
        enabled = enabled,
        shape = RoundedCornerShape(18.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = color,
            contentColor = contentColor,
            disabledContainerColor = Palette.SurfaceHigh,
            disabledContentColor = Palette.TextMuted,
        ),
        contentPadding = PaddingValues(horizontal = 20.dp, vertical = 12.dp),
    ) {
        if (icon != null) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(22.dp))
            Spacer(Modifier.width(10.dp))
        }
        Text(text, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
    }
}

@Composable
fun SecondaryButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    icon: ImageVector? = null,
    contentColor: Color = Palette.Text,
) {
    OutlinedButton(
        onClick = onClick,
        modifier = modifier.heightIn(min = 48.dp),
        enabled = enabled,
        shape = RoundedCornerShape(16.dp),
        border = BorderStroke(1.dp, Palette.Outline),
        colors = ButtonDefaults.outlinedButtonColors(contentColor = contentColor),
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
    ) {
        if (icon != null) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(8.dp))
        }
        Text(text, style = MaterialTheme.typography.labelLarge, textAlign = TextAlign.Center)
    }
}

/** 片手の親指で押す、映像のまわりの操作。[state] は読み上げに使う（「入」「切」など）。 */
@Composable
fun ToolButton(
    icon: ImageVector,
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    active: Boolean = false,
    alert: Boolean = false,
    state: String? = null,
    /** 名前の長いボタンを並べる板では2行にする。大きい字でも、何のボタンか読めるように。 */
    labelLines: Int = 1,
) {
    val container = when {
        alert -> Palette.Live
        active -> Palette.Accent
        else -> Palette.SurfaceHigh
    }
    val content = when {
        !enabled -> Palette.TextMuted.copy(alpha = 0.5f)
        alert -> Color.White
        active -> Palette.OnAccent
        else -> Palette.Text
    }
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp),
        modifier = modifier
            .clip(RoundedCornerShape(16.dp))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics(mergeDescendants = true) { state?.let { stateDescription = it } }
            .padding(vertical = 6.dp),
    ) {
        Box(Modifier.size(48.dp).background(container, CircleShape), contentAlignment = Alignment.Center) {
            Icon(icon, contentDescription = null, tint = content, modifier = Modifier.size(24.dp))
        }
        Text(
            label,
            style = MaterialTheme.typography.labelSmall,
            color = if (enabled) Palette.Text else Palette.TextMuted.copy(alpha = 0.5f),
            textAlign = TextAlign.Center,
            maxLines = labelLines,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** 映像の上に載せる短い表示。 */
@Composable
fun Pill(
    modifier: Modifier = Modifier,
    color: Color = Palette.Scrim,
    onClick: (() -> Unit)? = null,
    onClickLabel: String? = null,
    content: @Composable RowScope.() -> Unit,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = modifier
            .clip(CircleShape)
            .background(color)
            .then(if (onClick != null) Modifier.clickable(onClickLabel = onClickLabel, role = Role.Button, onClick = onClick) else Modifier)
            .heightIn(min = 32.dp)
            .padding(horizontal = 12.dp, vertical = 5.dp),
        content = content,
    )
}

enum class NoticeTone { INFO, WARNING, DANGER }

/** 顔を探すモデルを動かせないとき。色あいとフィルターは効くので、「補正」とだけは書かない。 */
const val FACE_FAILED = "この端末で顔の補正を動かせませんでした。"

/** 起きていることと、次の一手。読み上げにも、出たときに伝える。 */
@Composable
fun NoticeBar(
    text: String,
    modifier: Modifier = Modifier,
    tone: NoticeTone = NoticeTone.WARNING,
    icon: ImageVector = if (tone == NoticeTone.INFO) AppIcons.Info else AppIcons.Warning,
    action: String? = null,
    onAction: () -> Unit = {},
) {
    val (background, foreground) = when (tone) {
        NoticeTone.INFO -> Palette.SurfaceHigh to Palette.Text
        NoticeTone.WARNING -> Palette.Warning to Palette.OnWarning
        NoticeTone.DANGER -> Palette.Live to Color.White
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(background)
            .semantics { liveRegion = LiveRegionMode.Polite }
            .padding(start = 14.dp, end = if (action != null) 4.dp else 14.dp),
    ) {
        Icon(icon, contentDescription = null, tint = foreground, modifier = Modifier.size(20.dp))
        Text(
            text,
            style = MaterialTheme.typography.bodyMedium,
            color = foreground,
            modifier = Modifier.weight(1f).padding(horizontal = 10.dp, vertical = 11.dp),
        )
        if (action != null) {
            Text(
                action,
                style = MaterialTheme.typography.labelLarge,
                color = foreground,
                modifier = Modifier
                    .clip(RoundedCornerShape(10.dp))
                    .clickable(role = Role.Button, onClick = onAction)
                    .padding(horizontal = 12.dp, vertical = 13.dp),
            )
        }
    }
}

/**
 * 下から出る操作の板。映像を隠さないように、外側は暗くしない。外を触るか戻るで閉じる。
 * 横向きでは右側に出す。
 */
@Composable
fun BottomPanel(
    title: String,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
    trailing: @Composable (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    BackHandler(onBack = onClose)
    BoxWithConstraints(modifier.fillMaxSize()) {
        val sideways = maxWidth > maxHeight
        // 読み上げでは、下の「閉じる」を使う。
        val close by rememberUpdatedState(onClose)
        Box(Modifier.fillMaxSize().pointerInput(Unit) { detectTapGestures { close() } })
        val shape = if (sideways) {
            RoundedCornerShape(topStart = 24.dp, bottomStart = 24.dp)
        } else {
            RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp)
        }
        Surface(
            color = Palette.Surface,
            contentColor = Palette.Text,
            shape = shape,
            modifier = if (sideways) {
                Modifier.align(Alignment.CenterEnd).width(minOf(maxWidth * 0.52f, 420.dp)).heightIn(min = maxHeight)
            } else {
                Modifier.align(Alignment.BottomCenter).fillMaxWidth().heightIn(max = maxHeight * 0.8f)
            },
        ) {
            Column(Modifier.imePadding().navigationBarsPadding()) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp, top = 10.dp),
                ) {
                    Text(
                        title,
                        style = MaterialTheme.typography.titleMedium,
                        modifier = Modifier.weight(1f).semantics { heading() },
                    )
                    trailing?.invoke()
                    IconButton(onClick = onClose) { Icon(AppIcons.Close, contentDescription = "閉じる") }
                }
                Column(
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                    modifier = Modifier
                        .weight(1f, fill = false)
                        .verticalScroll(rememberScrollState())
                        .padding(start = 20.dp, end = 20.dp, top = 6.dp, bottom = 20.dp),
                    content = content,
                )
            }
        }
    }
}

/** 選択肢を横に並べたもの。1つだけ選ぶ。 */
@Composable
fun <T> Choice(
    options: List<T>,
    selected: T?,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    label: (T) -> String,
) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .background(Palette.SurfaceHigh)
            .padding(4.dp)
            .selectableGroup(),
    ) {
        options.forEach { option ->
            val on = option == selected
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .weight(1f)
                    .heightIn(min = 44.dp)
                    .clip(RoundedCornerShape(11.dp))
                    .background(if (on) Palette.Accent else Color.Transparent)
                    .selectable(selected = on, enabled = enabled, role = Role.RadioButton) { onSelect(option) }
                    .padding(horizontal = 4.dp, vertical = 6.dp),
            ) {
                Text(
                    label(option),
                    style = MaterialTheme.typography.labelLarge,
                    color = when {
                        on -> Palette.OnAccent
                        enabled -> Palette.Text
                        else -> Palette.TextMuted
                    },
                    textAlign = TextAlign.Center,
                )
            }
        }
    }
}

/** 丸い札の選択。数が多いときは [androidx.compose.foundation.layout.FlowRow] に並べる。 */
@Composable
fun ChoiceChip(text: String, selected: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier, icon: ImageVector? = null) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        modifier = modifier
            .clip(CircleShape)
            .background(if (selected) Palette.Accent else Palette.SurfaceHigh)
            .selectable(selected = selected, role = Role.RadioButton, onClick = onClick)
            .heightIn(min = 44.dp)
            .padding(horizontal = 16.dp, vertical = 8.dp),
    ) {
        val color = if (selected) Palette.OnAccent else Palette.Text
        if (icon != null) Icon(icon, contentDescription = null, tint = color, modifier = Modifier.size(18.dp))
        Text(text, style = MaterialTheme.typography.labelLarge, color = color, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
fun LabeledSlider(
    label: String,
    value: Float,
    onChange: (Float) -> Unit,
    modifier: Modifier = Modifier,
    range: ClosedFloatingPointRange<Float> = 0f..1f,
    steps: Int = 0,
    enabled: Boolean = true,
    valueText: String = "${Math.round(value * 100)}",
    onFinished: () -> Unit = {},
) {
    Column(modifier) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(label, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
            Text(valueText, style = MaterialTheme.typography.bodyMedium.tabular, color = Palette.TextMuted)
        }
        val state = remember(range, steps) { SliderState(value.coerceIn(range), steps, range) }
        state.value = value.coerceIn(range)
        Slider(
            state = state,
            onValueChange = onChange,
            enabled = enabled,
            onValueChangeFinished = onFinished,
            modifier = Modifier.semantics {
                contentDescription = label
                stateDescription = valueText
            },
        )
    }
}

/** 設定の行。右に値・スイッチ・矢印のどれかを置く。 */
@Composable
fun SettingRow(
    title: String,
    modifier: Modifier = Modifier,
    description: String? = null,
    icon: ImageVector? = null,
    value: String? = null,
    enabled: Boolean = true,
    badge: Boolean = false,
    onClick: (() -> Unit)? = null,
) {
    // 字を大きくしていると横に並ばないので、値を下に置く。
    val stacked = LocalDensity.current.fontScale > 1.3f
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .fillMaxWidth()
            .then(if (onClick != null) Modifier.clickable(enabled = enabled, role = Role.Button, onClick = onClick) else Modifier)
            .heightIn(min = 56.dp)
            .padding(horizontal = 20.dp, vertical = 10.dp),
    ) {
        if (icon != null) {
            Icon(icon, contentDescription = null, tint = Palette.TextMuted, modifier = Modifier.size(22.dp))
            Spacer(Modifier.width(16.dp))
        }
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            if (description != null) {
                Text(description, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
            }
            if (value != null && stacked) Text(value, style = MaterialTheme.typography.bodyMedium, color = Palette.Accent)
        }
        if (badge) {
            Box(Modifier.padding(start = 8.dp).size(8.dp).background(Palette.Live, CircleShape).semantics { contentDescription = "新しいお知らせ" })
        }
        if (value != null && !stacked) {
            Text(
                value,
                style = MaterialTheme.typography.bodyMedium,
                color = Palette.TextMuted,
                textAlign = TextAlign.End,
                modifier = Modifier.padding(start = 12.dp).widthIn(max = 160.dp),
            )
        }
        if (onClick != null) {
            Icon(AppIcons.KeyboardArrowRight, contentDescription = null, tint = Palette.TextMuted, modifier = Modifier.padding(start = 4.dp).size(22.dp))
        }
    }
}

@Composable
fun SwitchRow(
    title: String,
    checked: Boolean,
    onChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    description: String? = null,
    enabled: Boolean = true,
    horizontalPadding: Dp = 20.dp,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .fillMaxWidth()
            .toggleable(value = checked, enabled = enabled, role = Role.Switch, onValueChange = onChange)
            .heightIn(min = 56.dp)
            .padding(horizontal = horizontalPadding, vertical = 8.dp),
    ) {
        Column(Modifier.weight(1f).padding(end = 16.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, color = if (enabled) Palette.Text else Palette.TextMuted)
            if (description != null) Text(description, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
        }
        Switch(checked = checked, onCheckedChange = null, enabled = enabled)
    }
}

@Composable
fun SectionTitle(text: String, modifier: Modifier = Modifier) {
    Text(
        text,
        style = MaterialTheme.typography.labelLarge,
        color = Palette.Accent,
        modifier = modifier.padding(start = 20.dp, end = 20.dp, top = 20.dp, bottom = 6.dp).semantics { heading() },
    )
}

/** 映像の無い画面の共通の枠。横向きでも読みやすい幅に収める。 */
@Composable
fun Page(
    title: String,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    actions: @Composable RowScope.() -> Unit = {},
    bottom: @Composable (() -> Unit)? = null,
    content: @Composable () -> Unit,
) {
    BackHandler(onBack = onBack)
    Surface(modifier.fillMaxSize(), color = Palette.Background, contentColor = Palette.Text) {
        Box(Modifier.windowInsetsPadding(WindowInsets.safeDrawing), contentAlignment = Alignment.TopCenter) {
            Column(Modifier.widthIn(max = 640.dp).fillMaxSize()) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 4.dp)) {
                    IconButton(onClick = onBack) { Icon(AppIcons.ArrowBack, contentDescription = "戻る") }
                    Text(
                        title,
                        style = MaterialTheme.typography.titleLarge,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f).padding(start = 4.dp).semantics { heading() },
                    )
                    actions()
                }
                Box(Modifier.weight(1f).fillMaxWidth()) { content() }
                if (bottom != null) Box(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp)) { bottom() }
            }
        }
    }
}

/** 中身がまだ無いとき。 */
@Composable
fun EmptyState(icon: ImageVector, title: String, modifier: Modifier = Modifier, body: String? = null) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
        modifier = modifier.fillMaxWidth().padding(horizontal = 32.dp, vertical = 56.dp),
    ) {
        Icon(icon, contentDescription = null, tint = Palette.TextMuted, modifier = Modifier.size(36.dp))
        Text(title, style = MaterialTheme.typography.titleMedium, textAlign = TextAlign.Center)
        if (body != null) Text(body, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted, textAlign = TextAlign.Center)
    }
}

/** 取り消せない操作の前に、もう一度聞く。 */
@Composable
fun ConfirmDialog(
    title: String,
    confirm: String,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
    body: String? = null,
    /** null なら、閉じるだけの知らせにする。 */
    dismiss: String? = "やめる",
    danger: Boolean = true,
) {
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Palette.Surface,
        title = { Text(title, style = MaterialTheme.typography.titleLarge) },
        text = body?.let { { Text(it, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted) } },
        confirmButton = {
            androidx.compose.material3.TextButton(
                onClick = {
                    onDismiss()
                    onConfirm()
                },
            ) { Text(confirm, color = if (danger) MaterialTheme.colorScheme.error else Palette.Accent) }
        },
        dismissButton = dismiss?.let { { androidx.compose.material3.TextButton(onClick = onDismiss) { Text(it, color = Palette.Text) } } },
    )
}
