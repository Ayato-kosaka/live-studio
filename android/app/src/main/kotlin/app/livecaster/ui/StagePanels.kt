package app.livecaster.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp
import app.livecaster.core.scene.ReactionKind
import app.livecaster.media.overlay.emoji

/** 感情の効果（F-25）。続けて押せるように、押しても閉じない。 */
@Composable
fun ReactionPanel(onReact: (ReactionKind) -> Unit, onClose: () -> Unit) {
    BottomPanel("演出", onClose) {
        ReactionKind.entries.chunked(4).forEach { row ->
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                row.forEach { kind ->
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically),
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(16.dp))
                            .background(Palette.SurfaceHigh)
                            .clickable(role = Role.Button) { onReact(kind) }
                            .heightIn(min = 84.dp)
                            .padding(vertical = 8.dp),
                    ) {
                        // 絵は、下の字と同じ意味なので読み上げない。
                        Text(kind.emoji, style = MaterialTheme.typography.headlineMedium, modifier = Modifier.clearAndSetSemantics { })
                        Text(reactionText(kind), style = MaterialTheme.typography.labelMedium, maxLines = 1)
                    }
                }
            }
        }
    }
}

internal fun reactionText(kind: ReactionKind) = when (kind) {
    ReactionKind.LAUGH -> "笑い"
    ReactionKind.SURPRISE -> "驚き"
    ReactionKind.LOVE -> "大好き"
    ReactionKind.SAD -> "悲しい"
    ReactionKind.ANGRY -> "怒り"
    ReactionKind.CLAP -> "拍手"
    ReactionKind.CHEER -> "お祝い"
    ReactionKind.THANKS -> "感謝"
}
