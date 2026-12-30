package app.livecaster.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private val Colors = darkColorScheme(
    primary = Color(0xFF6FD6D0),
    onPrimary = Color(0xFF003735),
    background = Color(0xFF101418),
    onBackground = Color(0xFFE6EAED),
    surface = Color(0xFF101418),
    onSurface = Color(0xFFE6EAED),
)

/** 暗い配色だけを使う。配信中の画面の電力と、暗い場所での映り込みを抑えるため。 */
@Composable
fun LiveCasterTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = Colors, content = content)
}
