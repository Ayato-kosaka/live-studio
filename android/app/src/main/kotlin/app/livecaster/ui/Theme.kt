package app.livecaster.ui

import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineBreak
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

object Palette {
    val Background = Color(0xFF0B0E11)
    val Surface = Color(0xFF151A1F)
    val SurfaceHigh = Color(0xFF212930)
    val Outline = Color(0xFF38434C)
    val Text = Color(0xFFF1F4F6)
    val TextMuted = Color(0xFFAAB5BE)
    val Accent = Color(0xFF74DDD6)
    val OnAccent = Color(0xFF00302E)

    /** 配信中と、始める・終えるだけに使う。 */
    val Live = Color(0xFFE5323E)
    val Warning = Color(0xFFFFC757)
    val OnWarning = Color(0xFF2E2000)
    val Good = Color(0xFF7ED895)

    /** 映像の上に字を載せるときの下地。 */
    val Scrim = Color(0xB30B0E11)
}

private val Colors = darkColorScheme(
    primary = Palette.Accent,
    onPrimary = Palette.OnAccent,
    primaryContainer = Color(0xFF1C4A48),
    onPrimaryContainer = Color(0xFFC4F5F1),
    secondaryContainer = Color(0xFF1C4A48),
    onSecondaryContainer = Color(0xFFC4F5F1),
    background = Palette.Background,
    onBackground = Palette.Text,
    surface = Palette.Background,
    onSurface = Palette.Text,
    surfaceVariant = Palette.SurfaceHigh,
    onSurfaceVariant = Palette.TextMuted,
    surfaceContainerLowest = Palette.Background,
    surfaceContainerLow = Palette.Surface,
    surfaceContainer = Palette.Surface,
    surfaceContainerHigh = Palette.Surface,
    surfaceContainerHighest = Palette.SurfaceHigh,
    outline = Palette.Outline,
    outlineVariant = Palette.Outline,
    error = Color(0xFFFF8A8F),
    onError = Color(0xFF3B0508),
)

private val Type = Typography().run {
    // 日本語の行の折り返しを、文節の切れ目に寄せる。
    fun TextStyle.ja(size: Int, line: Int, weight: FontWeight) =
        copy(fontSize = size.sp, lineHeight = line.sp, fontWeight = weight, letterSpacing = 0.sp, lineBreak = LineBreak.Heading)
    copy(
        headlineMedium = headlineMedium.ja(24, 32, FontWeight.Bold),
        titleLarge = titleLarge.ja(20, 28, FontWeight.Bold),
        titleMedium = titleMedium.ja(16, 24, FontWeight.SemiBold),
        bodyLarge = bodyLarge.ja(16, 24, FontWeight.Normal),
        bodyMedium = bodyMedium.ja(14, 21, FontWeight.Normal),
        labelLarge = labelLarge.ja(15, 20, FontWeight.SemiBold),
        labelMedium = labelMedium.ja(12, 16, FontWeight.Medium),
        labelSmall = labelSmall.ja(11, 15, FontWeight.Medium),
    )
}

private val AppShapes = Shapes(
    small = RoundedCornerShape(10.dp),
    medium = RoundedCornerShape(14.dp),
    large = RoundedCornerShape(20.dp),
    extraLarge = RoundedCornerShape(28.dp),
)

/** 時間・速さのように毎秒変わる数。幅が変わって揺れないようにする。 */
val TextStyle.tabular: TextStyle get() = copy(fontFeatureSettings = "tnum")

/** 暗い配色だけを使う。配信中の画面の電力と、暗い場所での映り込みを抑えるため。 */
@Composable
fun LiveCasterTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = Colors, typography = Type, shapes = AppShapes) {
        CompositionLocalProvider(LocalContentColor provides Palette.Text, content = content)
    }
}
