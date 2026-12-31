package app.livecaster.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.metrics.SessionSummary
import app.livecaster.core.youtube.AuthState
import app.livecaster.store.Recap
import app.livecaster.ui.icons.AppIcons
import java.io.File
import java.util.Locale

/** 過去の配信。 */
@Composable
fun RecapsScreen(model: AppViewModel) {
    val recaps by model.recaps.collectAsStateWithLifecycle()
    val past by model.studio.past.collectAsStateWithLifecycle()
    val auth by model.authState.collectAsStateWithLifecycle()
    val context = LocalContext.current
    // この端末にまとめのあるものは、上の一覧だけに出す。
    val others = remember(past, recaps) { past.items.orEmpty().filter { all -> recaps.none { it.watchUrl == all.watchUrl } } }
    LaunchedEffect(Unit) { model.refreshRecaps() }
    LaunchedEffect(auth) { if (auth == AuthState.SIGNED_IN && model.canUseAccount) model.studio.loadPast() }
    Page("過去の配信", model::back) {
        if (recaps.isEmpty() && others.isEmpty()) EmptyState(AppIcons.History, "まだ配信がありません", body = "配信を終えると、ここにまとめが残ります。")
        LazyColumn(Modifier.fillMaxSize()) {
            items(recaps, key = { it.id }) { recap ->
                SettingRow(
                    recap.title.ifBlank { dateTimeText(recap.summary.header.startedAtEpochMs) },
                    description = if (recap.title.isBlank()) null else dateTimeText(recap.summary.header.startedAtEpochMs),
                    value = durationText(recap.summary.durationMs),
                    onClick = { model.open(Screen.RecapDetail(recap.id)) },
                )
            }
            if (others.isNotEmpty()) item {
                SectionTitle("YouTube にある配信")
                DevelopedWithYouTube(model)
            }
            items(others, key = { "youtube-${it.id}" }) { broadcast ->
                SettingRow(
                    broadcast.title,
                    description = broadcast.actualStartMs?.let { dateTimeText(it) },
                    value = privacyText(broadcast.privacy),
                    onClick = { if (!context.openLink(broadcast.watchUrl)) model.say("開けるアプリがありません") },
                )
            }
        }
    }
}

/** 配信1回のまとめ（F-14）。 */
@Composable
fun RecapScreen(model: AppViewModel, id: String) {
    val recaps by model.recaps.collectAsStateWithLifecycle()
    val recap = recaps.firstOrNull { it.id == id } ?: return
    val summary = recap.summary
    val context = LocalContext.current
    val files = remember(recap) { recap.recordings.map(::File).filter(File::isFile) }
    var deleting by rememberSaveable { mutableStateOf(false) }
    val export = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri -> uri?.let { model.exportRecord(recap, it) } }

    Page(
        "配信のまとめ",
        model::back,
        actions = { IconButton(onClick = { deleting = true }) { Icon(AppIcons.Delete, contentDescription = "このまとめを消す") } },
        bottom = { PrimaryButton("閉じる", onClick = model::home, modifier = Modifier.fillMaxWidth()) },
    ) {
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Column(Modifier.padding(top = 4.dp)) {
                if (recap.title.isNotBlank()) Text(recap.title, style = MaterialTheme.typography.titleLarge)
                Text(dateTimeText(summary.header.startedAtEpochMs), style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
            }
            if (recap.leftOpenBroadcastId != null) {
                NoticeBar("YouTube では、まだ配信が終わっていません。", action = "終える", onAction = { model.closeLeftOpen(recap) })
            }
            Column(
                Modifier.fillMaxWidth().background(Palette.Surface, RoundedCornerShape(20.dp)).padding(20.dp).semantics(mergeDescendants = true) { },
            ) {
                Text("配信した時間", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
                Text(clockText(summary.durationMs), style = MaterialTheme.typography.headlineMedium.tabular)
                Text(stability(summary), style = MaterialTheme.typography.bodyMedium, color = if (summary.disconnects == 0) Palette.Good else Palette.Text)
            }
            // YouTube が出している数と、このアプリの数を混ぜない（YouTube の決まり）。
            recap.insights?.likes?.let {
                Heading("YouTube の数字")
                Facts(listOf(RecapFact("高評価", countText(it))))
                DevelopedWithYouTube(model)
            }
            Heading("このアプリの数字", note = "この端末で測った値と、YouTube から受け取った分を数えた値です。YouTube の数字ではないので、YouTube Studio とは合わないことがあります。")
            Facts(facts(summary))
            recap.insights?.let { InsightsSection(it, summary.durationMs) }
            if (recap.recordings.isNotEmpty()) Recordings(model, recap, files)
            recap.watchUrl?.let { url ->
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    SecondaryButton("視聴ページ", icon = AppIcons.OpenInNew, modifier = Modifier.weight(1f), onClick = { if (!context.openLink(url)) model.say("開けるアプリがありません") })
                    SecondaryButton("URL を送る", icon = AppIcons.Share, modifier = Modifier.weight(1f), onClick = { context.shareText(url) })
                }
            }
            SecondaryButton(
                "計測の記録を書き出す",
                icon = AppIcons.Download,
                onClick = { export.launch("live-${summary.header.startedAtEpochMs}.json") },
                modifier = Modifier.fillMaxWidth(),
            )
            Text("温度・画質・回線の1秒ごとの記録です。コメントと配信キーは入りません。", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted, modifier = Modifier.padding(bottom = 12.dp))
        }
    }
    if (deleting) {
        ConfirmDialog(
            "このまとめを消しますか",
            body = if (files.isEmpty()) "YouTube の配信は消えません。" else "このアプリに残っている録画も消えます。ギャラリーに保存した分と、YouTube の配信は残ります。",
            confirm = "消す",
            onConfirm = { model.deleteRecap(recap) },
            onDismiss = { deleting = false },
        )
    }
}

@Composable
private fun Recordings(model: AppViewModel, recap: Recap, files: List<File>) {
    val context = LocalContext.current
    Column(
        Modifier.fillMaxWidth().background(Palette.Surface, RoundedCornerShape(20.dp)).padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("録画", style = MaterialTheme.typography.titleMedium)
        Text(
            if (files.isEmpty()) "録画のファイルはもうありません" else "${files.size}本・${sizeText(files.sumOf(File::length))}",
            style = MaterialTheme.typography.bodyMedium,
            color = Palette.TextMuted,
        )
        if (recap.recordingInterrupted) Text("途中で止まりました。そこまでの分は見られます。", style = MaterialTheme.typography.bodyMedium, color = Palette.Warning)
        if (files.isNotEmpty()) {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                SecondaryButton("ギャラリーに保存", icon = AppIcons.Download, modifier = Modifier.weight(1f), onClick = { model.saveToGallery(files) })
                SecondaryButton("送る", icon = AppIcons.Share, modifier = Modifier.weight(1f), onClick = { Gallery.share(context, files) })
            }
        }
    }
}

private fun stability(summary: SessionSummary): String = if (summary.disconnects == 0) {
    "一度も途切れませんでした"
} else {
    "途切れた回数 ${summary.disconnects}・合わせて${durationText(summary.disconnectedMs)}"
}

private data class RecapFact(val label: String, val value: String, val note: String? = null)

/** 測れなかったものは出さない（0 と見分けがつかなくなるため）。 */
private fun facts(summary: SessionSummary): List<RecapFact> = listOfNotNull(
    summary.peakViewers?.let { RecapFact("いちばん多いときの視聴", "${countText(it)}人", "ときどき読んだ人数の中で") },
    summary.chatReceived.takeIf { it > 0 }?.let { RecapFact("受け取ったコメント", "${countText(it)}件") },
    RecapFact("平均の送信", speedText(summary.averageKbps)),
    summary.averageFps.takeIf { it > 0 }?.let { RecapFact("平均のコマ数", "%.1f".format(Locale.ROOT, it), droppedNote(summary)) },
    summary.maxBatteryC?.let { max -> RecapFact("いちばん熱いとき", temperatureText(max), summary.severeMs?.takeIf { it > 0 }?.let { "とても熱い状態 ${durationText(it)}" }) },
    summary.batteryPercentUsed?.takeIf { it > 0 }?.let { RecapFact("使った電池", "$it%") },
)

private fun droppedNote(summary: SessionSummary): String? {
    val dropped = summary.droppedByEncoder + summary.droppedByNetwork
    return if (dropped > 0) "落としたコマ ${countText(dropped)}" else null
}

@Composable
private fun Heading(title: String, note: String? = null) = Column(Modifier.padding(top = 6.dp)) {
    Text(title, style = MaterialTheme.typography.titleMedium, modifier = Modifier.semantics { heading() })
    if (note != null) Text(note, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
}

@Composable
private fun Facts(facts: List<RecapFact>) = facts.chunked(2).forEach { pair ->
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.height(IntrinsicSize.Max)) {
        pair.forEach { FactCard(it, Modifier.weight(1f).fillMaxHeight()) }
        if (pair.size == 1) Column(Modifier.weight(1f)) { }
    }
}

@Composable
private fun FactCard(fact: RecapFact, modifier: Modifier) {
    Column(modifier.background(Palette.Surface, RoundedCornerShape(18.dp)).padding(16.dp).semantics(mergeDescendants = true) { }) {
        Text(fact.label, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
        Text(fact.value, style = MaterialTheme.typography.titleLarge.tabular)
        if (fact.note != null) Text(fact.note, style = MaterialTheme.typography.labelMedium, color = Palette.TextMuted)
    }
}
