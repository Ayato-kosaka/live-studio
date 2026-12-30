package app.livecaster.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.ui.icons.AppIcons

/** YouTube のチャンネルのページ。 */
fun channelUrl(channelId: String) = "https://www.youtube.com/channel/$channelId"

/**
 * どの配信に、どのチャンネルとして操作するか（YouTube の決まり）。送る・消す・止める・枠を変える所には、必ず添える。
 * 名前を読めていなくても操作は止めない。配信中に、荒らしを止められなくなる方が困る。
 */
@Composable
fun ActingChannel(model: AppViewModel, modifier: Modifier = Modifier, broadcastTitle: String? = null) {
    val account by model.account.collectAsStateWithLifecycle()
    val name = account.channel?.title
    val target = broadcastTitle?.takeIf { it.isNotBlank() }?.let { "配信「$it」を、" }.orEmpty()
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(
            when {
                name != null -> "$target「$name」として操作します"
                account.loading -> "$target 操作するチャンネルを読み込んでいます".trim()
                else -> "${target}ログインしているチャンネルとして操作します。名前は読めていません"
            },
            style = MaterialTheme.typography.bodyMedium,
            color = Palette.TextMuted,
            modifier = Modifier.weight(1f),
        )
        if (name == null && !account.loading) TextButton(onClick = model::refreshAccount) { Text("読み直す") }
    }
}

/** 確かめの画面に添える、操作するチャンネル。 */
@Composable
fun actingText(model: AppViewModel): String {
    val account by model.account.collectAsStateWithLifecycle()
    return account.channel?.let { "「${it.title}」として操作します。" } ?: "ログインしているチャンネルとして操作します。"
}

/** 相手のチャンネルへのリンク。 */
@Composable
fun ChannelLink(model: AppViewModel, author: ChatAuthor, modifier: Modifier = Modifier) {
    val open = rememberLink(model)
    Row(
        modifier.heightIn(min = 48.dp).clickable(role = Role.Button, onClickLabel = "YouTube でチャンネルを開く") { open(channelUrl(author.channelId)) },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(author.displayName, style = MaterialTheme.typography.bodyLarge, color = Palette.Accent, textDecoration = TextDecoration.Underline, modifier = Modifier.weight(1f, fill = false))
        Icon(AppIcons.OpenInNew, contentDescription = null, tint = Palette.Accent, modifier = Modifier.padding(start = 6.dp).size(16.dp))
    }
}

/** 見たくない人を隠す・YouTube に報告する。ログインしていなくても、割り当てが無くても使える。 */
@Composable
fun HideAndReport(model: AppViewModel, author: ChatAuthor, watchUrl: String?, onDone: () -> Unit) {
    val open = rememberLink(model)
    var reporting by remember { mutableStateOf(false) }
    if (author.isOwner) return
    SecondaryButton("この人を隠す", icon = AppIcons.VisibilityOff, modifier = Modifier.fillMaxWidth(), onClick = {
        model.hide(author)
        onDone()
    })
    if (watchUrl == null) return
    SecondaryButton("YouTube に報告する", icon = AppIcons.OpenInNew, modifier = Modifier.fillMaxWidth(), onClick = { reporting = true })
    if (reporting) {
        ConfirmDialog(
            title = "YouTube で報告します",
            body = "YouTube のアプリで開いた配信のチャットから、このコメントを押して「報告」を選んでください。",
            confirm = "YouTube を開く",
            danger = false,
            onConfirm = { open(watchUrl) },
            onDismiss = { reporting = false },
        )
    }
}
