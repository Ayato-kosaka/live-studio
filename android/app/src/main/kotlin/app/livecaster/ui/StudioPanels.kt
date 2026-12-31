package app.livecaster.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.control.OptionalLoad
import app.livecaster.core.control.allows
import app.livecaster.core.youtube.AdSchedule
import app.livecaster.core.youtube.Moderator
import app.livecaster.live.LiveStatus
import app.livecaster.live.Restriction
import app.livecaster.ui.icons.AppIcons
import app.livecaster.ui.icons.StudioIcons
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch

/** YouTube Studio の、その配信の管理画面。このアプリでできない操作（低速・メンバー限定・ブロックなど）はここへ送る。 */
fun studioUrl(broadcastId: String): String = "https://studio.youtube.com/video/$broadcastId/livestreaming"

private val AD_MINUTES = listOf(6, 12, 18, 30, 60)

/** 続けて押して、広告を重ねて入れないため。 */
private const val AD_WAIT_MS = 120_000L

/** 広告（F-32）。使えるチャンネルだけに出す。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun AdsPanel(model: AppViewModel, onClose: () -> Unit) {
    val ads by model.studio.ads.collectAsStateWithLifecycle()
    val status = ads.status ?: return
    val broadcastId = ads.broadcastId ?: return
    val context = LocalContext.current
    BottomPanel("広告", onClose) {
        if (!status.on) {
            Text("この配信では広告を切ってあります。", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
            SecondaryButton("YouTube Studio で変える", icon = AppIcons.OpenInNew, modifier = Modifier.fillMaxWidth(), onClick = { if (!context.openLink(studioUrl(broadcastId))) model.say(NO_APP) })
            return@BottomPanel
        }
        ActingChannel(model)
        val now = rememberNow(model.graph.parts.clock)
        val waiting = ads.insertedAtMs?.let { now - it < AD_WAIT_MS } == true
        SecondaryButton(
            if (waiting) "広告を入れました" else "いま広告を入れる",
            icon = AppIcons.Campaign,
            enabled = !ads.busy && !waiting,
            onClick = model.studio::insertAd,
            modifier = Modifier.fillMaxWidth(),
        )
        Text("自動で入れる間隔", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
        val every = (status.schedule as? AdSchedule.Every)?.seconds
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            ChoiceChip("入れない", selected = status.schedule == AdSchedule.Off, onClick = { model.studio.setAdSchedule(AdSchedule.Off) })
            AD_MINUTES.forEach { minutes ->
                ChoiceChip("${minutes}分", selected = every == minutes * 60, onClick = { model.studio.setAdSchedule(AdSchedule.Every(minutes * 60)) })
            }
            // Studio でほかの間隔や、おまかせを選んであるとき。
            if (status.schedule == AdSchedule.ByYouTube) ChoiceChip("おまかせ", selected = true, onClick = { })
            if (every != null && every / 60 !in AD_MINUTES) ChoiceChip("${every / 60}分", selected = true, onClick = { })
        }
    }
}

private const val NO_APP = "開けるアプリがありません"

/** 配信キーで配信しているときに、公開の配信の URL からコメントを読む（F-35）。 */
@Composable
fun PublicChatPanel(model: AppViewModel, status: LiveStatus, onClose: () -> Unit) {
    BottomPanel("コメントを読む", onClose) {
        val live = status.publicLive
        if (live != null) {
            Text(live.title, style = MaterialTheme.typography.bodyLarge)
            DevelopedWithYouTube(model)
            Text("この配信のコメントを読んでいます。", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
            SecondaryButton("読むのをやめる", modifier = Modifier.fillMaxWidth(), onClick = {
                model.controller.stopPublicChat()
                onClose()
            })
            return@BottomPanel
        }
        var url by rememberSaveable { mutableStateOf("") }
        var problem by remember { mutableStateOf<String?>(null) }
        var searching by remember { mutableStateOf(false) }
        val scope = rememberCoroutineScope()
        Text("公開している配信の URL を入れると、ログインせずにコメントを読めます。", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
        OutlinedTextField(
            value = url,
            onValueChange = {
                url = it.trim().take(200)
                problem = null
            },
            label = { Text("配信の URL") },
            singleLine = true,
            isError = problem != null,
            supportingText = problem?.let { { Text(it) } },
            shape = RoundedCornerShape(14.dp),
            modifier = Modifier.fillMaxWidth(),
        )
        PrimaryButton(if (searching) "探しています" else "読む", enabled = url.isNotBlank() && !searching, modifier = Modifier.fillMaxWidth(), onClick = {
            searching = true
            scope.launch {
                problem = model.studio.readPublicChat(url)
                searching = false
                if (problem == null) onClose()
            }
        })
    }
}

/** 書き込みを止める長さ。API に渡せるのは24時間まで。 */
private val RESTRICT_SECONDS = listOf(60L to "1分", 300L to "5分", 600L to "10分", 1_800L to "30分", 3_600L to "1時間", 86_400L to "24時間")

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun RestrictChoices(onSelect: (Long) -> Unit) {
    Text("止める長さ", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        RESTRICT_SECONDS.forEach { (seconds, label) -> ChoiceChip(label, selected = false, onClick = { onSelect(seconds) }) }
    }
}

/** 任命のボタンと、その前の確かめ。全部の配信に効くので、1回で決めさせない。 */
@Composable
fun AppointButton(model: AppViewModel, chatId: String, author: ChatAuthor, onDone: () -> Unit) {
    var confirming by remember { mutableStateOf(false) }
    SecondaryButton("モデレーターにする", icon = StudioIcons.AdminPanelSettings, modifier = Modifier.fillMaxWidth(), onClick = { confirming = true })
    if (confirming) {
        ConfirmDialog(
            title = "${author.displayName} をモデレーターにしますか",
            body = "${actingText(model)}これからの配信でも、コメントを消したり、人を止めたりできるようになります。\n\n任せる人: ${channelUrl(author.channelId)}",
            confirm = "モデレーターにする",
            danger = false,
            onConfirm = {
                model.studio.appoint(chatId, author)
                onDone()
            },
            onDismiss = { confirming = false },
        )
    }
}

/** コメントの管理。書き込みを止めた人・モデレーター・Studio への道。 */
@Composable
fun RestrictionsScreen(model: AppViewModel, status: LiveStatus) {
    val hub = model.chat ?: return
    val moderation = model.moderation
    val restrictions by remember(moderation) { moderation?.restrictions ?: MutableStateFlow(emptyList()) }.collectAsStateWithLifecycle()
    val hidden by hub.hidden.collectAsStateWithLifecycle()
    val moderators by model.studio.moderators.collectAsStateWithLifecycle()
    val broadcast = status.broadcast
    val context = LocalContext.current
    var removing by remember { mutableStateOf<Moderator?>(null) }
    LaunchedEffect(Unit) {
        while (true) {
            moderation?.dropExpired()
            delay(5_000)
        }
    }
    LaunchedEffect(broadcast?.liveChatId) { broadcast?.liveChatId?.let(model.studio::loadModerators) }
    Page("コメントの管理", model::back) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 20.dp)) {
            SectionTitle("隠した人")
            Muted(if (hidden.isEmpty()) "まだいません。コメントを触ると、その人を隠せます。" else "この端末と配信の画面に出しません。配信が終わると元に戻ります。")
            hidden.forEach { author -> PersonRow(model, author, detail = null) { SecondaryButton("戻す", onClick = { hub.showAuthor(author.channelId) }) } }
            if (broadcast?.liveChatId == null) return@Column
            ActingChannel(model, Modifier.padding(horizontal = 20.dp, vertical = 6.dp), broadcast.title)
            SectionTitle("書き込みを止めた人")
            if (restrictions.isEmpty()) Muted("この配信で止めた人はいません。")
            restrictions.forEach { RestrictedRow(model, it, onRelease = { model.release(it) }) }
            if (model.studio.isAvailable) {
                SectionTitle("モデレーター")
                DevelopedWithYouTube(model)
                when {
                    moderators.items == null && moderators.loading -> Muted("読み込んでいます。")
                    moderators.failed -> Muted("モデレーターを読めませんでした。")
                    moderators.items.isNullOrEmpty() -> Muted("まだいません。コメントを触ると、その人をモデレーターにできます。")
                }
                moderators.items.orEmpty().forEach { moderator ->
                    PersonRow(model, ChatAuthor(moderator.channelId, moderator.name), detail = null) { SecondaryButton("外す", onClick = { removing = moderator }) }
                }
            }
            SectionTitle("ほかの設定")
            Muted("低速モード・メンバー限定・ブロックは YouTube Studio で変えられます。")
            SecondaryButton(
                "YouTube Studio を開く",
                icon = AppIcons.OpenInNew,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 6.dp),
                onClick = { if (!context.openLink(studioUrl(broadcast.id))) model.say(NO_APP) },
            )
        }
    }
    removing?.let { moderator ->
        ConfirmDialog(
            title = "${moderator.name} をモデレーターから外しますか",
            body = actingText(model),
            confirm = "外す",
            onConfirm = { model.studio.dismiss(moderator) },
            onDismiss = { removing = null },
        )
    }
}

@Composable
private fun Muted(text: String) {
    Text(text, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted, modifier = Modifier.padding(horizontal = 20.dp, vertical = 6.dp))
}

@Composable
private fun RestrictedRow(model: AppViewModel, restriction: Restriction, onRelease: () -> Unit) =
    PersonRow(model, restriction.author, detail = restriction.untilEpochMs?.let { "${timeText(it)} まで" } ?: "解除するまで") { SecondaryButton("解除", onClick = onRelease) }

@Composable
private fun PersonRow(model: AppViewModel, author: ChatAuthor, detail: String?, action: @Composable () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 8.dp)) {
        Initial(author)
        Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
            ChannelLink(model, author)
            if (detail != null) Text(detail, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
        }
        action()
    }
}

/** ギフトの絵。取れないとき・本体が熱いときは印にする。 */
@Composable
fun GiftImage(model: AppViewModel, status: LiveStatus, gift: ChatEvent.Gift, modifier: Modifier = Modifier) {
    val images = model.studio.giftImages
    val allowed = status.quality?.thermalLevel?.allows(OptionalLoad.COMMENT_IMAGES) != false
    val url = gift.imageUrl
    val image by produceState(url?.let(images::cached), url, allowed) { if (value == null && url != null && allowed) value = images.get(url) }
    val shown = image
    if (shown != null) {
        Image(remember(shown) { shown.asImageBitmap() }, contentDescription = null, modifier = modifier.size(48.dp))
    } else {
        Box(modifier.size(48.dp).background(Palette.OnWarning.copy(alpha = 0.12f), RoundedCornerShape(12.dp)), contentAlignment = Alignment.Center) {
            Icon(StudioIcons.CardGiftcard, contentDescription = null, tint = Palette.OnWarning, modifier = Modifier.size(26.dp))
        }
    }
}
