package app.livecaster.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatConnection
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.chat.SpamReason
import app.livecaster.core.remote.Feature
import app.livecaster.live.LiveStatus
import app.livecaster.live.authorOrNull
import app.livecaster.ui.icons.AppIcons
import app.livecaster.ui.icons.StudioIcons
import kotlinx.coroutines.launch

/** 映像の上に流す、新しいコメント。触ると一覧を開く。 */
@Composable
fun CommentOverlay(model: AppViewModel, scale: Float, modifier: Modifier = Modifier, onOpen: () -> Unit) {
    val hub = model.chat ?: return
    val display by hub.display.collectAsStateWithLifecycle()
    val pinned by hub.pinned.collectAsStateWithLifecycle()
    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.Bottom)) {
        val recent = display.events.takeLast(OVERLAY_COUNT)
        if (recent.isEmpty()) {
            Pill(onClick = onOpen, onClickLabel = "コメントを開く") {
                Icon(AppIcons.Chat, contentDescription = null, modifier = Modifier.size(16.dp))
                Text("コメント", style = MaterialTheme.typography.labelMedium)
            }
        } else {
            val list = rememberLazyListState()
            LazyColumn(
                state = list,
                reverseLayout = true,
                userScrollEnabled = false,
                verticalArrangement = Arrangement.spacedBy(5.dp),
                modifier = Modifier.weight(1f, fill = false).fadeTop(list.canScrollForward).clickable(onClickLabel = "コメントを開く", role = Role.Button, onClick = onOpen),
            ) {
                items(recent.asReversed(), key = { it.dedupeKey }) { OverlayLine(it, scale) }
            }
            YouTubeLogo("コメントを開く", Modifier.background(Palette.Scrim, RoundedCornerShape(12.dp)), onOpen)
        }
        pinned?.let { event ->
            Pill(onClick = hub::unpin, onClickLabel = "固定を外す", color = Palette.Accent) {
                Icon(AppIcons.PushPin, contentDescription = null, tint = Palette.OnAccent, modifier = Modifier.size(14.dp))
                Text(
                    event.body().ifBlank { event.headline().orEmpty() },
                    style = MaterialTheme.typography.labelMedium,
                    color = Palette.OnAccent,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                Icon(AppIcons.Close, contentDescription = null, tint = Palette.OnAccent, modifier = Modifier.size(14.dp))
            }
        }
    }
}

private const val OVERLAY_COUNT = 8

/** 映像の上では、名前より本文を読めるようにする。 */
private fun String.shortened(): String = if (codePointCount(0, length) <= 12) this else substring(0, offsetByCodePoints(0, 11)) + "…"

/** 上へ流れて消えていくところを、切れて見えないようにぼかす。 */
private fun Modifier.fadeTop(on: Boolean) = if (!on) this else graphicsLayer(compositingStrategy = CompositingStrategy.Offscreen).drawWithContent {
    drawContent()
    drawRect(Brush.verticalGradient(listOf(Color.Transparent, Color.Black), endY = 36.dp.toPx()), blendMode = BlendMode.DstIn)
}

@Composable
private fun OverlayLine(event: ChatEvent, scale: Float) {
    val support = event is ChatEvent.Support
    val style = MaterialTheme.typography.bodyMedium.let { it.copy(fontSize = it.fontSize * scale, lineHeight = it.lineHeight * scale) }
    Text(
        buildAnnotatedString {
            event.authorOrNull?.let { withStyle(SpanStyle(fontWeight = FontWeight.Bold, color = if (support) Palette.OnWarning else Palette.Accent)) { append(it.displayName.shortened()) } }
            event.headline()?.let {
                append("  ")
                withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(it) }
            }
            event.body().takeIf { it.isNotBlank() }?.let { append("  $it") }
        },
        style = style,
        color = if (support) Palette.OnWarning else Palette.Text,
        maxLines = 3,
        overflow = TextOverflow.Ellipsis,
        modifier = Modifier
            .clip(RoundedCornerShape(12.dp))
            .background(if (support) Palette.Warning else Palette.Scrim)
            .padding(horizontal = 10.dp, vertical = 5.dp),
    )
}

private enum class CommentFilter(val label: String) { ALL("すべて"), SUPPORT("投げ銭・加入"), SUSPECT("迷惑かも") }

/** コメントの一覧。固定・送信・投稿者の管理（F-10）。 */
@Composable
fun CommentsScreen(model: AppViewModel, status: LiveStatus) {
    val hub = model.chat ?: return
    val display by hub.display.collectAsStateWithLifecycle()
    val state by hub.state.collectAsStateWithLifecycle()
    val pinned by hub.pinned.collectAsStateWithLifecycle()
    var filter by rememberSaveable { mutableStateOf(CommentFilter.ALL) }
    var picked by remember { mutableStateOf<ChatEvent?>(null) }
    val totals by model.controller.supportTotals.collectAsStateWithLifecycle()
    val suspects by model.controller.suspects.collectAsStateWithLifecycle()
    val reasons = remember(suspects) { suspects.associate { it.event.id to it.reason } }
    val events = remember(display, filter, suspects) {
        when (filter) {
            CommentFilter.ALL -> display.events
            CommentFilter.SUPPORT -> display.events.filterIsInstance<ChatEvent.Support>()
            CommentFilter.SUSPECT -> suspects.asReversed().map { it.event }
        }
    }
    val canManage = status.broadcast?.liveChatId != null
    val hidden by hub.hidden.collectAsStateWithLifecycle()
    val filters = if (canManage && model.isOn(Feature.CHAT_MODERATION)) CommentFilter.entries else CommentFilter.entries - CommentFilter.SUSPECT
    val list = rememberLazyListState()
    val scope = rememberCoroutineScope()
    // いちばん下（新しい方）を見ているときだけ、新しいコメントに付いていく。
    val atNewest by remember { derivedStateOf { list.firstVisibleItemIndex <= 1 } }
    LaunchedEffect(events.lastOrNull()?.dedupeKey) { if (atNewest) list.scrollToItem(0) }

    Box {
        Page(
            title = "コメント",
            onBack = model::back,
            actions = {
                if (canManage || hidden.isNotEmpty()) IconButton(onClick = { model.open(Screen.Restrictions) }) { Icon(StudioIcons.AdminPanelSettings, contentDescription = "コメントの管理") }
            },
            // URL から読んでいるだけの配信には、書き込めない。
            bottom = if (status.publicLive == null) ({ Composer(model, enabled = canManage, broadcastTitle = status.broadcast?.title) }) else null,
        ) {
            Column(Modifier.fillMaxSize()) {
                DevelopedWithYouTube(model)
                Choice(filters, filter, { filter = it }, Modifier.padding(horizontal = 20.dp)) {
                    if (it == CommentFilter.SUSPECT && suspects.isNotEmpty()) "${it.label} ${suspects.size}" else it.label
                }
                if (filter == CommentFilter.SUPPORT) totals?.let { SupportTotals(it, Modifier.padding(horizontal = 20.dp, vertical = 6.dp)) }
                // 何も無いときは、真ん中の文が同じことを言う。
                status.chatStalledText()?.takeIf { events.isNotEmpty() }?.let {
                    NoticeBar(it, Modifier.padding(horizontal = 20.dp, vertical = 8.dp), tone = NoticeTone.INFO, icon = AppIcons.Chat)
                }
                pinned?.let { PinnedBar(it, onUnpin = hub::unpin) }
                Box(Modifier.weight(1f).fillMaxWidth()) {
                    if (events.isEmpty()) {
                        EmptyState(
                            AppIcons.Chat,
                            when (state.connection) {
                                ChatConnection.CONNECTING -> "コメントを待っています"
                                ChatConnection.RETRYING -> "コメントを読み直しています"
                                ChatConnection.QUOTA_EXHAUSTED -> "今日はこれ以上読めません"
                                ChatConnection.AUTH_REQUIRED -> "ログインし直すと読めます"
                                ChatConnection.LIVE, ChatConnection.STOPPED, ChatConnection.ENDED ->
                                    when (filter) {
                                        CommentFilter.ALL -> "コメントはまだありません"
                                        CommentFilter.SUPPORT -> "投げ銭・加入はまだありません"
                                        CommentFilter.SUSPECT -> "迷惑かもしれないコメントはありません"
                                    }
                            },
                        )
                    }
                    LazyColumn(state = list, reverseLayout = true, contentPadding = PaddingValues(vertical = 8.dp), modifier = Modifier.fillMaxSize()) {
                        items(events.asReversed(), key = { it.dedupeKey }) { event ->
                            CommentRow(model, status, event, isPinned = pinned?.dedupeKey == event.dedupeKey, reason = reasons[event.id], onClick = { picked = event })
                        }
                    }
                    if (!atNewest) {
                        Pill(
                            Modifier.align(Alignment.BottomCenter).padding(10.dp).heightIn(min = 44.dp),
                            color = Palette.Accent,
                            onClick = { scope.launch { list.animateScrollToItem(0) } },
                        ) {
                            Icon(AppIcons.KeyboardArrowDown, contentDescription = null, tint = Palette.OnAccent, modifier = Modifier.size(18.dp))
                            Text("新しいコメントへ", style = MaterialTheme.typography.labelLarge, color = Palette.OnAccent)
                        }
                    }
                }
            }
        }
        picked?.let { event ->
            CommentPanel(model, status, event, isPinned = pinned?.dedupeKey == event.dedupeKey, reason = reasons[event.id], fromSame = display.events, onClose = { picked = null })
        }
    }
}

@Composable
private fun PinnedBar(event: ChatEvent, onUnpin: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 20.dp, end = 20.dp, top = 10.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(MaterialTheme.colorScheme.primaryContainer)
            .padding(start = 14.dp),
    ) {
        Icon(AppIcons.PushPin, contentDescription = "配信に固定中", tint = Palette.Accent, modifier = Modifier.size(18.dp))
        Column(Modifier.weight(1f).padding(horizontal = 12.dp, vertical = 8.dp)) {
            event.authorOrNull?.let { Text(it.displayName, style = MaterialTheme.typography.labelMedium, color = Palette.Accent) }
            Text(event.body().ifBlank { event.headline().orEmpty() }, style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        IconButton(onClick = onUnpin) { Icon(AppIcons.Close, contentDescription = "固定を外す") }
    }
}

@Composable
private fun CommentRow(model: AppViewModel, status: LiveStatus, event: ChatEvent, isPinned: Boolean, reason: SpamReason?, onClick: () -> Unit) {
    val support = event as? ChatEvent.Support
    val author = event.authorOrNull
    Row(
        Modifier
            .fillMaxWidth()
            .then(if (author != null) Modifier.clickable(role = Role.Button, onClickLabel = "操作を開く", onClick = onClick) else Modifier)
            .padding(horizontal = 20.dp, vertical = 7.dp),
    ) {
        if (author != null) {
            Initial(author)
            Spacer(Modifier.width(12.dp))
        }
        Column(
            verticalArrangement = Arrangement.spacedBy(2.dp),
            modifier = if (support != null) {
                Modifier.weight(1f).clip(RoundedCornerShape(14.dp)).background(Palette.Warning).padding(horizontal = 14.dp, vertical = 10.dp)
            } else {
                Modifier.weight(1f)
            },
        ) {
            val base = if (support != null) Palette.OnWarning else Palette.Text
            if (author != null) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        author.displayName,
                        style = MaterialTheme.typography.labelMedium,
                        color = if (support != null) base else Palette.TextMuted,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                    author.role()?.let { Text(it, style = MaterialTheme.typography.labelSmall, color = if (support != null) base else Palette.Accent) }
                    if (isPinned) Icon(AppIcons.PushPin, contentDescription = "配信に固定中", tint = if (support != null) base else Palette.Accent, modifier = Modifier.size(14.dp))
                    Text(timeText(event.publishedAtMs), style = MaterialTheme.typography.labelSmall, color = if (support != null) base else Palette.TextMuted)
                }
            }
            reason?.let { Text(it.text(), style = MaterialTheme.typography.labelMedium, color = Palette.Warning) }
            if (event is ChatEvent.Gift) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    GiftImage(model, status, event)
                    Text(event.headline().orEmpty(), style = MaterialTheme.typography.titleMedium, color = base)
                }
            } else {
                event.headline()?.let { Text(it, style = MaterialTheme.typography.titleMedium, color = base) }
            }
            event.body().takeIf { it.isNotBlank() }?.let {
                Text(it, style = MaterialTheme.typography.bodyLarge, color = if (author == null) Palette.TextMuted else base)
            }
        }
    }
}

private fun SpamReason.text(): String = when (this) {
    SpamReason.REPEATED -> "同じ文のくり返し"
    SpamReason.FLOOD -> "短い間の連投"
    SpamReason.COPIED_LINK -> "何人もが貼っているリンク"
}

fun ChatAuthor.role(): String? = when {
    isOwner -> "配信者"
    isModerator -> "モデレーター"
    isMember -> "メンバー"
    else -> null
}

/** 顔の絵の代わり。1人ごとに画像を取りに行かない（配信中の通信と熱を増やさないため）。 */
@Composable
internal fun Initial(author: ChatAuthor) {
    val hue = Math.floorMod(author.channelId.hashCode() * 47, 360).toFloat()
    Box(
        Modifier.size(34.dp).background(Color.hsl(hue, 0.35f, 0.36f), CircleShape).clearAndSetSemantics { },
        contentAlignment = Alignment.Center,
    ) {
        Text(author.displayName.trimStart('@').take(1).ifBlank { "？" }, style = MaterialTheme.typography.labelLarge, color = Color.White)
    }
}

@Composable
private fun Composer(model: AppViewModel, enabled: Boolean, broadcastTitle: String?) {
    var text by rememberSaveable { mutableStateOf("") }
    var sending by remember { mutableStateOf(false) }
    val send = {
        val body = text.trim()
        if (enabled && !sending && body.isNotEmpty()) {
            sending = true
            model.send(body, onSent = { text = "" }, onDone = { sending = false })
        }
    }
    Column {
        // どの名前で、どの配信に書き込むか。
        if (enabled) ActingChannel(model, Modifier.padding(bottom = 6.dp), broadcastTitle)
        Row(verticalAlignment = Alignment.Bottom) {
            OutlinedTextField(
                value = text,
                onValueChange = { text = it.take(MAX_COMMENT) },
                enabled = enabled,
                placeholder = { Text("コメントを書く") },
                maxLines = 4,
                shape = RoundedCornerShape(18.dp),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                keyboardActions = KeyboardActions(onSend = { send() }),
                modifier = Modifier.weight(1f),
            )
            IconButton(onClick = send, enabled = enabled && !sending && text.isNotBlank(), modifier = Modifier.padding(start = 6.dp, bottom = 4.dp).size(48.dp)) {
                Icon(AppIcons.Send, contentDescription = "送る", tint = if (text.isNotBlank()) Palette.Accent else Palette.TextMuted)
            }
        }
    }
}

/** YouTube のチャットの上限。 */
private const val MAX_COMMENT = 200

/** 1件のコメントと、その人への操作。 */
@Composable
private fun CommentPanel(model: AppViewModel, status: LiveStatus, event: ChatEvent, isPinned: Boolean, reason: SpamReason?, fromSame: List<ChatEvent>, onClose: () -> Unit) {
    val author = event.authorOrNull ?: return
    val chatId = status.broadcast?.liveChatId
    var confirming by remember { mutableStateOf(false) }
    var timing by remember { mutableStateOf(false) }
    BottomPanel("コメント", onClose) {
        ChannelLink(model, author)
        Text(event.body().ifBlank { event.headline().orEmpty() }, style = MaterialTheme.typography.bodyLarge)
        PrimaryButton(
            if (isPinned) "固定を外す" else "配信に固定する",
            icon = AppIcons.PushPin,
            onClick = {
                if (isPinned) model.chat?.unpin() else model.pin(event)
                onClose()
            },
            modifier = Modifier.fillMaxWidth(),
        )
        HideAndReport(model, author, status.broadcast?.watchUrl ?: status.publicLive?.watchUrl, onClose)
        // 自分とモデレーターは止められない（YouTube の決まり）。
        if (chatId != null && !author.isOwner && !author.isModerator && model.isOn(Feature.CHAT_MODERATION)) {
            ActingChannel(model, broadcastTitle = status.broadcast.title)
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                SecondaryButton("コメントを消す", icon = AppIcons.Delete, modifier = Modifier.weight(1f), onClick = {
                    model.deleteComment(event)
                    onClose()
                })
                SecondaryButton("一時停止", icon = AppIcons.HourglassEmpty, modifier = Modifier.weight(1f), onClick = { timing = !timing })
            }
            if (timing) {
                RestrictChoices { seconds ->
                    model.restrict(author, seconds)
                    onClose()
                }
            }
            if (model.studio.isAvailable) AppointButton(model, chatId, author, onClose)
            SecondaryButton(
                "この人を追放する",
                icon = AppIcons.Block,
                contentColor = MaterialTheme.colorScheme.error,
                modifier = Modifier.fillMaxWidth(),
                onClick = { confirming = true },
            )
            if (reason != null && event is ChatEvent.Text) {
                SecondaryButton("迷惑ではない", icon = AppIcons.Check, modifier = Modifier.fillMaxWidth(), onClick = {
                    model.controller.notSpam(event)
                    onClose()
                })
            }
        }
        val others = fromSame.filter { it.authorOrNull?.channelId == author.channelId && it.dedupeKey != event.dedupeKey }.takeLast(5)
        if (others.isNotEmpty()) {
            Text("この人のコメント", style = MaterialTheme.typography.labelLarge, color = Palette.TextMuted)
            others.asReversed().forEach {
                Text(it.body().ifBlank { it.headline().orEmpty() }, style = MaterialTheme.typography.bodyMedium)
            }
        }
    }
    if (confirming) {
        ConfirmDialog(
            title = "${author.displayName} を追放しますか",
            body = "${actingText(model)}このチャンネルのチャットに書き込めなくなります。「コメントの管理」から解除できます。\n\n追放する人: ${channelUrl(author.channelId)}",
            confirm = "追放する",
            onConfirm = {
                model.restrict(author, durationSec = null)
                onClose()
            },
            onDismiss = { confirming = false },
        )
    }
}
