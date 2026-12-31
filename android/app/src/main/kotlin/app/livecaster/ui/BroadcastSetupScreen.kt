package app.livecaster.ui

import android.graphics.BitmapFactory
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DatePicker
import androidx.compose.material3.DatePickerDialog
import androidx.compose.material3.DisplayMode
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TimePicker
import androidx.compose.material3.rememberDatePickerState
import androidx.compose.material3.rememberTimePickerState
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.BroadcastSetup
import app.livecaster.core.youtube.Latency
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.VideoCategory
import app.livecaster.store.AppSettings
import app.livecaster.ui.icons.AppIcons
import app.livecaster.ui.icons.StudioIcons
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.temporal.ChronoUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 説明・カテゴリ・サムネイル・遅延（F-31）。変えたものは、次の配信にも使う。 */
@Composable
fun BroadcastSetupScreen(model: AppViewModel) {
    val loaded by model.settings.collectAsStateWithLifecycle()
    val settings = loaded ?: return
    val studio = model.studio
    val categories by studio.categories.collectAsStateWithLifecycle()
    var choosing by rememberSaveable { mutableStateOf(false) }
    var description by rememberSaveable { mutableStateOf(settings.setup.description) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri -> uri?.let(studio::chooseThumbnail) }
    fun change(edit: (BroadcastSetup) -> BroadcastSetup) = model.change { it.copy(setup = edit(it.setup)) }
    LaunchedEffect(Unit) { studio.loadCategories() }

    Page("配信の設定", model::back, bottom = { PrimaryButton("決める", onClick = model::back, modifier = Modifier.fillMaxWidth()) }) {
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 4.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text("変えるまで、次の配信にも使います。", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
            Text("サムネイル", style = MaterialTheme.typography.labelLarge, color = Palette.Accent)
            Thumbnail(model.graph.thumbnails.file(settings.thumbnail))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                SecondaryButton(
                    if (settings.thumbnail == null) "画像を選ぶ" else "替える",
                    icon = AppIcons.Image,
                    modifier = Modifier.weight(1f),
                    onClick = { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
                )
                if (settings.thumbnail != null) SecondaryButton("外す", icon = AppIcons.Delete, modifier = Modifier.weight(1f), onClick = studio::clearThumbnail)
            }
            OutlinedTextField(
                value = description,
                onValueChange = { value ->
                    description = value.take(BroadcastSetup.MAX_DESCRIPTION)
                    change { it.copy(description = description) }
                },
                label = { Text("説明") },
                minLines = 3,
                maxLines = 8,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth(),
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f).padding(end = 12.dp)) {
                    Text("カテゴリ", style = MaterialTheme.typography.bodyLarge)
                    Text(categoryText(settings.setup.categoryId, categories.items), style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
                }
                SecondaryButton("選ぶ", onClick = {
                    studio.loadCategories()
                    choosing = true
                })
            }
            Text("遅延", style = MaterialTheme.typography.bodyLarge)
            Choice(Latency.entries, settings.setup.latency, { choice -> change { it.copy(latency = choice) } }) {
                when (it) {
                    Latency.NORMAL -> "通常"
                    Latency.LOW -> "低い"
                    Latency.ULTRA_LOW -> "とても低い"
                }
            }
            Text(
                when (settings.setup.latency) {
                    Latency.NORMAL -> "いちばん止まりにくい設定です。"
                    Latency.LOW -> "コメントに早めに返せます。"
                    Latency.ULTRA_LOW -> "ほぼその場で話せます。1080p までで、見る人の回線によっては止まりやすくなります。"
                },
                style = MaterialTheme.typography.bodyMedium,
                color = Palette.TextMuted,
            )
            SwitchRow("見る人が巻き戻せる", settings.setup.dvr, { on -> change { it.copy(dvr = on) } }, horizontalPadding = 0.dp)
        }
    }
    if (choosing) {
        BottomPanel("カテゴリ", onClose = { choosing = false }) {
            CategoryChoices(categories, settings.setup.categoryId) { id ->
                change { it.copy(categoryId = id) }
                choosing = false
            }
        }
    }
}

private fun categoryText(id: String?, all: List<VideoCategory>?): String = when (id) {
    null -> "決めていません"
    else -> all?.firstOrNull { it.id == id }?.title ?: "選んであります"
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CategoryChoices(categories: Listing<VideoCategory>, selected: String?, onSelect: (String?) -> Unit) {
    if (categories.failed) Text("カテゴリを読めませんでした。", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
    if (categories.loading) CircularProgressIndicator(color = Palette.Accent)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        ChoiceChip("決めない", selected = selected == null, onClick = { onSelect(null) })
        categories.items.orEmpty().forEach { ChoiceChip(it.title, selected = selected == it.id, onClick = { onSelect(it.id) }) }
    }
}

@Composable
private fun Thumbnail(file: File?) {
    val image by produceState<androidx.compose.ui.graphics.ImageBitmap?>(null, file) {
        value = file?.let { withContext(Dispatchers.IO) { BitmapFactory.decodeFile(it.path) } }?.asImageBitmap()
    }
    Box(
        Modifier.widthIn(max = 230.dp).fillMaxWidth().aspectRatio(16f / 9f).clip(RoundedCornerShape(14.dp)).background(Palette.SurfaceHigh),
        contentAlignment = Alignment.Center,
    ) {
        val shown = image
        if (shown != null) {
            Image(shown, contentDescription = "選んだサムネイル", contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        } else {
            Icon(AppIcons.Image, contentDescription = null, tint = Palette.TextMuted, modifier = Modifier.size(32.dp))
        }
    }
}

/** 予約した配信の一覧（F-31）。始める・URL を送る・取り消す。 */
@Composable
fun PlannedScreen(model: AppViewModel) {
    val loaded by model.settings.collectAsStateWithLifecycle()
    val settings = loaded ?: return
    val planned by model.studio.planned.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val zone = remember { ZoneId.systemDefault() }
    var cancelling by remember { mutableStateOf<Broadcast?>(null) }
    LaunchedEffect(Unit) { model.studio.loadPlanned() }
    Page(
        "予約した配信",
        model::back,
        bottom = { PrimaryButton("予約を作る", icon = StudioIcons.CalendarMonth, onClick = { model.studio.draft = PlanDraft(settings.title, settings.privacy, nextHour(model.graph.parts.clock.epochMs(), zone)) }, modifier = Modifier.fillMaxWidth()) },
    ) {
        val items = planned.items
        when {
            items == null && planned.loading -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator(color = Palette.Accent) }
            planned.failed -> EmptyState(AppIcons.WifiOff, "予約を読めませんでした")
            items.isNullOrEmpty() -> EmptyState(StudioIcons.CalendarMonth, "予約はありません", body = "予約すると、始める前に視聴 URL を配れます。")
        }
        LazyColumn(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (!items.isNullOrEmpty()) item { DevelopedWithYouTube(model) }
            items(items.orEmpty(), key = { it.id }) { broadcast ->
                Column(
                    Modifier.fillMaxWidth().padding(horizontal = 20.dp).background(Palette.Surface, RoundedCornerShape(18.dp)).padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Column {
                        Text(broadcast.title, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        Text(
                            listOfNotNull(broadcast.scheduledStartMs?.let { dateTimeText(it) }, privacyText(broadcast.privacy)).joinToString("・"),
                            style = MaterialTheme.typography.bodyMedium,
                            color = Palette.TextMuted,
                        )
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        SecondaryButton("始める", icon = AppIcons.Videocam, modifier = Modifier.weight(1f), onClick = {
                            model.home()
                            model.continueFrom(broadcast)
                        })
                        SecondaryButton("URL を送る", icon = AppIcons.Share, modifier = Modifier.weight(1f), onClick = { context.shareText(broadcast.watchUrl) })
                    }
                    TextButton(onClick = { cancelling = broadcast }) { Text("予約を取り消す", color = MaterialTheme.colorScheme.error) }
                }
            }
        }
    }
    model.studio.draft?.let { PlanPanel(model, settings, it, zone) }
    cancelling?.let { broadcast ->
        ConfirmDialog(
            "予約を取り消しますか",
            body = "${actingText(model)}「${broadcast.title}」の視聴 URL は使えなくなります。",
            confirm = "取り消す",
            onConfirm = { model.studio.cancel(broadcast) },
            onDismiss = { cancelling = null },
        )
    }
}

private enum class PlanPick { DATE, TIME }

@Composable
private fun PlanPanel(model: AppViewModel, settings: AppSettings, draft: PlanDraft, zone: ZoneId) {
    val studio = model.studio
    val at = draft.atEpochMs
    val onPick = { picked: Long -> studio.draft = draft.copy(atEpochMs = picked) }
    var picking by rememberSaveable { mutableStateOf<PlanPick?>(null) }
    var sending by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val kids = settings.madeForKids
    val future = at > model.graph.parts.clock.epochMs()
    BottomPanel("予約を作る", onClose = { studio.draft = null }) {
        OutlinedTextField(
            value = draft.title,
            onValueChange = { studio.draft = draft.copy(title = it.replace("\n", "").take(100)) },
            label = { Text("題") },
            singleLine = true,
            shape = RoundedCornerShape(14.dp),
            modifier = Modifier.fillMaxWidth(),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            SecondaryButton(dateText(at, zone), icon = StudioIcons.CalendarMonth, modifier = Modifier.weight(1.5f), onClick = { picking = PlanPick.DATE })
            SecondaryButton(timeText(at, zone), icon = AppIcons.Schedule, modifier = Modifier.weight(1f), onClick = { picking = PlanPick.TIME })
        }
        if (!future) Text("これからの日時を選んでください。", style = MaterialTheme.typography.bodyMedium, color = Palette.Warning)
        Choice(Privacy.entries, draft.privacy, { studio.draft = draft.copy(privacy = it) }, label = ::privacyText)
        Text("子ども向けの内容ですか", style = MaterialTheme.typography.bodyMedium)
        Choice(listOf(false, true), kids, { choice -> model.change { it.copy(madeForKids = choice) } }) { if (it) "子ども向け" else "子ども向けではない" }
        SecondaryButton("説明・サムネイルなど", icon = AppIcons.Tune, modifier = Modifier.fillMaxWidth(), onClick = { model.open(Screen.BroadcastSetup) })
        ActingChannel(model)
        PrimaryButton(
            if (sending) "予約しています" else "予約する",
            enabled = !sending && draft.title.isNotBlank() && kids != null && future,
            onClick = {
                sending = true
                scope.launch {
                    val done = studio.plan(draft, kids == true, settings)
                    sending = false
                    if (done) studio.draft = null
                }
            },
            modifier = Modifier.fillMaxWidth(),
        )
        UploadNotice(model, "予約する")
    }
    when (picking) {
        PlanPick.DATE -> PickDate(at, zone, onPick, onClose = { picking = null })
        PlanPick.TIME -> PickTime(at, zone, onPick, onClose = { picking = null })
        null -> Unit
    }
}

internal fun nextHour(nowMs: Long, zone: ZoneId): Long =
    Instant.ofEpochMilli(nowMs).atZone(zone).truncatedTo(ChronoUnit.HOURS).plusHours(1).toInstant().toEpochMilli()

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PickDate(at: Long, zone: ZoneId, onPick: (Long) -> Unit, onClose: () -> Unit) {
    val now = Instant.ofEpochMilli(at).atZone(zone)
    // 選ぶ部品は、日付を協定世界時の0時として扱う。
    val state = rememberDatePickerState(
        initialSelectedDateMillis = now.toLocalDate().atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli(),
        // 横向きでは暦が縦に収まらないので、数字で入れてもらう。
        initialDisplayMode = if (LocalWindowInfo.current.containerDpSize.height < 480.dp) DisplayMode.Input else DisplayMode.Picker,
    )
    DatePickerDialog(
        onDismissRequest = onClose,
        confirmButton = {
            TextButton(onClick = {
                state.selectedDateMillis?.let { picked ->
                    val date: LocalDate = Instant.ofEpochMilli(picked).atZone(ZoneOffset.UTC).toLocalDate()
                    onPick(date.atTime(now.toLocalTime()).atZone(zone).toInstant().toEpochMilli())
                }
                onClose()
            }) { Text("決める") }
        },
        dismissButton = { TextButton(onClick = onClose) { Text("やめる", color = Palette.Text) } },
    ) { DatePicker(state, title = null) }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PickTime(at: Long, zone: ZoneId, onPick: (Long) -> Unit, onClose: () -> Unit) {
    val now = Instant.ofEpochMilli(at).atZone(zone)
    val state = rememberTimePickerState(now.hour, now.minute, is24Hour = true)
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onClose,
        containerColor = Palette.Surface,
        title = { Text("始める時刻", style = MaterialTheme.typography.titleMedium) },
        text = { TimePicker(state) },
        confirmButton = {
            TextButton(onClick = {
                onPick(now.toLocalDate().atTime(LocalTime.of(state.hour, state.minute)).atZone(zone).toInstant().toEpochMilli())
                onClose()
            }) { Text("決める") }
        },
        dismissButton = { TextButton(onClick = onClose) { Text("やめる", color = Palette.Text) } },
    )
}
