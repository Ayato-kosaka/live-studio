package app.livecaster.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.BuildConfig
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.remote.Feature
import app.livecaster.core.youtube.AuthState
import app.livecaster.feedback.Feedback
import app.livecaster.feedback.FeedbackKind
import app.livecaster.live.LiveStatus
import app.livecaster.live.Stage
import app.livecaster.live.StreamDelay
import app.livecaster.live.limitedBy
import app.livecaster.media.EngineCapabilities
import app.livecaster.media.VideoMode
import app.livecaster.store.AppSettings
import app.livecaster.ui.icons.AppIcons
import kotlinx.coroutines.launch

@Composable
fun SettingsScreen(model: AppViewModel, status: LiveStatus) {
    val loaded by model.settings.collectAsStateWithLifecycle()
    val settings = loaded ?: return
    val hasKey by model.graph.keys.hasKey.collectAsStateWithLifecycle()
    val auth by model.authState.collectAsStateWithLifecycle()
    val account by model.account.collectAsStateWithLifecycle()
    val remote by model.remote.collectAsStateWithLifecycle()
    val profile by model.profile.collectAsStateWithLifecycle()
    var dialog by rememberSaveable { mutableStateOf<SettingDialog?>(null) }
    var confirmReset by rememberSaveable { mutableStateOf(false) }
    var confirmSignOut by rememberSaveable { mutableStateOf(false) }
    var erasing by rememberSaveable { mutableStateOf<Erasing?>(null) }
    LaunchedEffect(Unit) { model.loadProfile() }

    Page("設定", model::back) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
            SectionTitle("配信先")
            if (model.canSignIn) {
                SettingRow(
                    if (auth == AuthState.SIGNED_IN) "YouTube からログアウト" else "YouTube にログインしていません",
                    icon = AppIcons.Person,
                    description = account.channel?.title,
                    onClick = if (auth == AuthState.SIGNED_IN) ({ confirmSignOut = true }) else null,
                )
            }
            SettingRow("配信キー", icon = AppIcons.Key, value = if (hasKey) "保存してあります" else "まだありません", onClick = { dialog = SettingDialog.STREAM_KEY })

            SectionTitle("画質")
            SettingRow("解像度とコマ数", icon = AppIcons.Videocam, value = qualityText(settings.quality), onClick = { dialog = SettingDialog.QUALITY })
            if (model.canUseHevc(settings)) {
                SettingRow("圧縮の方式", icon = AppIcons.Tune, value = if (settings.hevc) "HEVC" else "H.264", onClick = { dialog = SettingDialog.CODEC })
            }
            SettingRow("キーフレームの間隔", icon = AppIcons.Schedule, value = "${settings.keyFrameIntervalSec}秒", onClick = { dialog = SettingDialog.KEY_FRAME })
            SettingRow("ビットレート", icon = AppIcons.SignalCellularAlt, value = speedText(settings.quality.videoBitrateKbps), onClick = { dialog = SettingDialog.BITRATE })
            if (model.isOn(Feature.STREAM_DELAY)) {
                SettingRow("配信を遅らせる", icon = AppIcons.History, value = delayText(settings.delaySec), onClick = { dialog = SettingDialog.DELAY })
            }
            if (model.isOn(Feature.PERSONALIZATION)) {
                SwitchRow(
                    "いつもの配信に合わせる",
                    checked = profile?.enabled == true,
                    onChange = model::setPersonalize,
                    enabled = profile != null,
                    description = "熱や回線の実績から、始めるときの画質を決めます。この端末の中だけで行います",
                )
                val count = profile?.outcomes?.size ?: 0
                if (count > 0) SettingRow("学んだ内容を消す", value = "${count}回ぶん", onClick = { confirmReset = true })
            }

            if (model.isOn(Feature.RECORDING)) {
                SectionTitle("録画")
                SwitchRow("配信と同時に録画する", settings.autoRecord, { on -> model.change { it.copy(autoRecord = on) } }, description = "この端末に保存します")
                SettingRow("ファイルを分ける長さ", value = "${settings.recordSplitMinutes}分", onClick = { dialog = SettingDialog.SPLIT })
            }

            SectionTitle("配信中")
            SwitchRow("通話中はマイクを切る", settings.muteDuringCalls, { on -> model.change { it.copy(muteDuringCalls = on) } }, description = "話した内容が配信に入らないようにします")
            SettingRow("自動で省電力表示にする", value = dimText(settings.dimAfterMinutes), onClick = { dialog = SettingDialog.DIM })
            if (model.canSignIn || model.canReadPublicChat) SettingRow("コメントの字の大きさ", value = scaleText(settings.commentScale), onClick = { dialog = SettingDialog.COMMENT_SCALE })

            SectionTitle("このアプリ")
            if (status.stage == Stage.PREPARING && model.isOn(Feature.COMPANION)) {
                SettingRow("リモコンとして使う", icon = AppIcons.Tune, description = "別の端末の配信を、この端末で操作します", onClick = { model.open(Screen.CompanionRemote) })
            }
            SettingRow("素材", icon = AppIcons.PhotoLibrary, onClick = { model.open(Screen.Library) })
            SettingRow("過去の配信", icon = AppIcons.History, onClick = { model.open(Screen.Recaps) })
            SettingRow("お知らせ", icon = AppIcons.Campaign, badge = model.hasNews(settings, remote), onClick = { model.open(Screen.Notices) })
            SettingRow("要望を送る", icon = AppIcons.Feedback, onClick = { model.open(Screen.SendFeedback) })
            SettingRow("使っている部品", icon = AppIcons.Info, onClick = { model.open(Screen.Licenses) })
            LegalRows(model)
            SettingRow("YouTube のデータを消す", description = "配信の題・視聴者数・コメント数・投げ銭の記録", onClick = { erasing = Erasing.YOUTUBE })
            SettingRow("この端末のデータを消す", description = "設定・場面・素材・録画・配信の記録の全部", onClick = { erasing = Erasing.EVERYTHING })
            SettingRow("版", value = BuildConfig.VERSION_NAME)
            if (model.canSignIn || model.canReadPublicChat) DevelopedWithYouTube(model)
        }
    }

    val close = { dialog = null }
    if (dialog in setOf(SettingDialog.QUALITY, SettingDialog.CODEC, SettingDialog.KEY_FRAME, SettingDialog.BITRATE, SettingDialog.DELAY, SettingDialog.SPLIT) && status.stage != Stage.PREPARING) {
        ConfirmDialog("配信中は変えられません", confirm = "閉じる", dismiss = null, danger = false, body = "配信を終えてから変えてください。", onConfirm = { }, onDismiss = close)
        return
    }
    when (dialog) {
        SettingDialog.STREAM_KEY -> StreamKeyPanel(model, close)
        SettingDialog.QUALITY -> QualityPanel(model, settings, close)
        SettingDialog.DELAY -> DelayPanel(model, settings, close)
        SettingDialog.CODEC -> CodecPanel(model, settings, close)
        SettingDialog.KEY_FRAME -> PickPanel(
            "キーフレームの間隔",
            AppSettings.KEY_FRAME_INTERVALS_SEC,
            settings.keyFrameIntervalSec,
            { "${it}秒" + if (it == 2) "（おすすめ）" else "" },
            { v -> model.change { it.copy(keyFrameIntervalSec = v) } },
            close,
        )
        SettingDialog.BITRATE -> PickPanel(
            "ビットレート",
            // 解像度に見合わない組は、縮めた画質よりも荒れるので出さない。
            AppSettings.BITRATES_KBPS.filter { it <= maxKbps(settings.quality) },
            settings.quality.videoBitrateKbps,
            { speedText(it) + if (it == AppSettings.defaultBitrateKbps(settings.quality.resolution, settings.quality.fps)) "（おすすめ）" else "" },
            { kbps -> model.change { it.copy(quality = it.quality.copy(videoBitrateKbps = kbps)) } },
            close,
        )
        SettingDialog.SPLIT -> PickPanel("ファイルを分ける長さ", AppSettings.SPLIT_MINUTES, settings.recordSplitMinutes, { "${it}分" }, { v -> model.change { it.copy(recordSplitMinutes = v) } }, close)
        SettingDialog.DIM -> PickPanel("自動で省電力表示にする", AppSettings.DIM_MINUTES, settings.dimAfterMinutes, ::dimText, { v -> model.change { it.copy(dimAfterMinutes = v) } }, close)
        SettingDialog.COMMENT_SCALE -> PickPanel("コメントの字の大きさ", AppSettings.COMMENT_SCALES, settings.commentScale, ::scaleText, { v -> model.change { it.copy(commentScale = v) } }, close)
        null -> Unit
    }
    if (confirmReset) {
        ConfirmDialog("学んだ内容を消しますか", confirm = "消す", body = "次の配信から、設定したとおりの画質で始めます。", onConfirm = model::resetProfile, onDismiss = { confirmReset = false })
    }
    if (confirmSignOut) {
        ConfirmDialog("ログアウトしますか", confirm = "ログアウト", body = "このアプリへの許可も取り消し、YouTube から受け取った題・数・投げ銭の記録をこの端末から消します。", onConfirm = model::signOut, onDismiss = { confirmSignOut = false })
    }
    val stopErasing = { erasing = null }
    when (erasing) {
        Erasing.YOUTUBE -> ConfirmDialog(
            "YouTube のデータを消しますか",
            confirm = "消す",
            body = "この端末に残っている、配信の題・視聴者数・高評価・コメント数・投げ銭の記録を消します。YouTube にある配信と、この端末の録画は残ります。",
            onConfirm = model::forgetYouTube,
            onDismiss = stopErasing,
        )
        Erasing.EVERYTHING -> ConfirmDialog(
            "この端末のデータを消しますか",
            confirm = "全部消す",
            body = "設定・場面・素材・配信キー・配信の記録と、このアプリの中の録画を消し、ログアウトして、アプリを閉じます。元に戻せません。\n\nギャラリーに保存した録画と、YouTube にある配信は残ります。",
            onConfirm = model::eraseEverything,
            onDismiss = stopErasing,
        )
        null -> Unit
    }
}

private enum class Erasing { YOUTUBE, EVERYTHING }

private enum class SettingDialog { STREAM_KEY, QUALITY, CODEC, KEY_FRAME, BITRATE, DELAY, SPLIT, DIM, COMMENT_SCALE }

private fun dimText(minutes: Int) = if (minutes == 0) "しない" else "操作しないまま${minutes}分"

private fun scaleText(scale: Float) = when {
    scale < 1f -> "小さめ"
    scale == 1f -> "ふつう"
    scale < 1.5f -> "大きめ"
    else -> "とても大きい"
}

private fun maxKbps(target: QualityTarget) = when (target.resolution) {
    Resolution.P1440 -> 24_000
    Resolution.P1080 -> 12_000
    Resolution.P720 -> 9_000
    Resolution.P480 -> 4_000
}

@Composable
private fun QualityPanel(model: AppViewModel, settings: AppSettings, onClose: () -> Unit) {
    fun set(resolution: Resolution, fps: Int) = model.change {
        it.copy(quality = QualityTarget(resolution, fps, AppSettings.defaultBitrateKbps(resolution, fps)))
    }
    BottomPanel("解像度とコマ数", onClose) {
        // この端末で始められない組と、止めてある組は出さない。
        val capabilities = model.capabilities
        val remote by model.remote.collectAsStateWithLifecycle()
        val high = remote.isOn(Feature.HIGH_QUALITY)
        val now = settings.limitedBy(remote).quality
        val resolutions = AppSettings.RESOLUTIONS.filter { it == now.resolution || capabilities.canSend(it, 30) && (high || it <= Resolution.P1080) }
        Choice(resolutions, now.resolution, { set(it, if (capabilities.canSend(it, now.fps)) now.fps else 30) }, label = ::resolutionText)
        val rates = listOf(30, 60).filter { it == now.fps || capabilities.canSend(now.resolution, it) && (high || it <= 30) }
        if (rates.size > 1) Choice(rates, now.fps, { set(now.resolution, it) }) { "${it}コマ" }
        Text(
            "熱くなったときや回線が細いときは、この画質から自動で下げて配信を続けます。",
            style = MaterialTheme.typography.bodyMedium,
            color = Palette.TextMuted,
        )
        PrimaryButton("決める", onClick = onClose, modifier = Modifier.fillMaxWidth())
    }
}

/** 始められる画質か。60コマは、カメラも出せるときだけ。 */
private fun EngineCapabilities.canSend(resolution: Resolution, fps: Int): Boolean =
    videoModes.any { it.resolution == resolution && it.fps == fps } && (fps <= 30 || cameras.any { it.maxFps >= fps })

private fun AppViewModel.canUseHevc(settings: AppSettings): Boolean =
    isOn(Feature.HEVC) && VideoMode(VideoCodec.HEVC, settings.quality.resolution, settings.quality.fps) in capabilities.videoModes

private fun delayText(seconds: Int) = if (seconds == 0) "しない" else "${seconds}秒"

@Composable
private fun DelayPanel(model: AppViewModel, settings: AppSettings, onClose: () -> Unit) {
    BottomPanel("配信を遅らせる", onClose) {
        Choice(AppSettings.DELAYS_SEC, settings.delaySec, { v -> model.change { it.copy(delaySec = v) } }, label = ::delayText)
        Text(
            "映してはいけないものが映ったとき、配信に出る前に止められます。コメントへの返事も、その分だけ遅れて届きます。",
            style = MaterialTheme.typography.bodyMedium,
            color = Palette.TextMuted,
        )
        val max = StreamDelay.maxVideoKbps(settings.delaySec * 1_000L)
        if (max != null && max < settings.quality.videoBitrateKbps) {
            Text("この長さでは、ビットレートは ${speedText(max)} までになります。", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
        }
        PrimaryButton("決める", onClick = onClose, modifier = Modifier.fillMaxWidth())
    }
}

@Composable
private fun CodecPanel(model: AppViewModel, settings: AppSettings, onClose: () -> Unit) {
    BottomPanel("圧縮の方式", onClose) {
        Choice(listOf(false, true), settings.hevc, { on -> model.change { it.copy(hevc = on) } }) { if (it) "HEVC" else "H.264（おすすめ）" }
        Text(
            "HEVC は、細い回線でも荒れにくくなります。配信がうまく映らないときは H.264 に戻してください。",
            style = MaterialTheme.typography.bodyMedium,
            color = Palette.TextMuted,
        )
        PrimaryButton("決める", onClick = onClose, modifier = Modifier.fillMaxWidth())
    }
}

@Composable
private fun <T> PickPanel(title: String, options: List<T>, selected: T, label: (T) -> String, onPick: (T) -> Unit, onClose: () -> Unit) {
    BottomPanel(title, onClose) {
        options.forEach { option ->
            ChoiceChip(label(option), selected = option == selected, modifier = Modifier.fillMaxWidth(), onClick = {
                onPick(option)
                onClose()
            })
        }
    }
}

/** お知らせ（F-15）。 */
@Composable
fun NoticesScreen(model: AppViewModel) {
    val remote by model.remote.collectAsStateWithLifecycle()
    val context = LocalContext.current
    LaunchedEffect(remote.notices) { if (remote.notices.isNotEmpty()) model.markNoticesRead() }
    Page("お知らせ", model::back) {
        if (remote.notices.isEmpty() && !remote.hasUpdate) EmptyState(AppIcons.Campaign, "お知らせはありません")
        LazyColumn(Modifier.fillMaxSize()) {
            if (remote.hasUpdate) {
                item { NoticeBar("新しい版があります。ストアから更新してください。", Modifier.padding(20.dp), tone = NoticeTone.INFO) }
            }
            items(remote.notices, key = { it.id }) { notice ->
                Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(notice.date.replace('-', '/'), style = MaterialTheme.typography.labelMedium, color = Palette.TextMuted)
                    Text(notice.title, style = MaterialTheme.typography.titleMedium)
                    if (notice.body.isNotBlank()) Text(notice.body, style = MaterialTheme.typography.bodyMedium)
                    notice.url?.takeIf { it.startsWith("https://") }?.let { url ->
                        SecondaryButton("くわしく見る", icon = AppIcons.OpenInNew, onClick = { if (!context.openLink(url)) model.say("開けるアプリがありません") })
                    }
                }
                HorizontalDivider(color = Palette.SurfaceHigh)
            }
        }
    }
}

/** 要望を送る（F-15）。付ける中身を、送る前に全部見せる。 */
@Composable
fun FeedbackScreen(model: AppViewModel) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var kind by rememberSaveable { mutableStateOf(FeedbackKind.REQUEST) }
    var text by rememberSaveable { mutableStateOf("") }
    var withDevice by rememberSaveable { mutableStateOf(true) }
    var sending by remember { mutableStateOf(false) }
    val device = remember { Feedback.deviceDescription() }
    Page(
        "要望を送る",
        model::back,
        bottom = {
            PrimaryButton(
                when {
                    !model.graph.feedback.sendsDirectly -> "送り先を選ぶ"
                    sending -> "送っています"
                    else -> "送る"
                },
                icon = AppIcons.Send,
                enabled = text.isNotBlank() && !sending,
                onClick = {
                    val feedback = Feedback(kind, text.trim(), device = device.takeIf { withDevice })
                    if (model.graph.feedback.sendsDirectly) {
                        sending = true
                        scope.launch {
                            val sent = model.sendFeedback(feedback)
                            sending = false
                            if (sent) {
                                model.say("送りました")
                                model.back()
                            } else {
                                model.say("送れませんでした。回線を確かめてください")
                            }
                        }
                    } else {
                        model.graph.feedback.share(context, feedback)
                    }
                },
                modifier = Modifier.fillMaxWidth(),
            )
        },
    ) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Choice(FeedbackKind.entries, kind, { kind = it }) {
                when (it) {
                    FeedbackKind.REQUEST -> "要望"
                    FeedbackKind.PROBLEM -> "不具合"
                    FeedbackKind.OTHER -> "そのほか"
                }
            }
            OutlinedTextField(
                text,
                { text = it.take(Feedback.MAX_LENGTH) },
                placeholder = { Text(if (kind == FeedbackKind.PROBLEM) "何をしたときに、どうなったか" else "ほしい機能や、変えてほしいところ") },
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth().heightIn(min = 160.dp),
            )
            SwitchRow("端末の名前を付ける", withDevice, { withDevice = it }, description = "$device / 版 ${BuildConfig.VERSION_NAME}", horizontalPadding = 0.dp)
        }
    }
}

@Composable
fun LicensesScreen(model: AppViewModel) {
    val context = LocalContext.current
    Page("使っている部品", model::back) {
        LazyColumn(Modifier.fillMaxSize()) {
            items(OpenSource.PARTS) { part ->
                SettingRow(part.name, description = part.license, onClick = { if (!context.openLink(part.url)) model.say("開けるアプリがありません") })
            }
        }
    }
}

/** アプリに入っている部品。正本は `NOTICE.md`。 */
object OpenSource {
    data class Part(val name: String, val license: String, val url: String)

    private const val APACHE = "Apache License 2.0"
    val PARTS = listOf(
        Part("Kotlin", APACHE, "https://github.com/JetBrains/kotlin"),
        Part("kotlinx.coroutines", APACHE, "https://github.com/Kotlin/kotlinx.coroutines"),
        Part("kotlinx.serialization", APACHE, "https://github.com/Kotlin/kotlinx.serialization"),
        Part("OkHttp・Okio", APACHE, "https://github.com/square/okhttp"),
        Part("AndroidX・Jetpack Compose・Room", APACHE, "https://github.com/androidx/androidx"),
        Part("Material Icons", APACHE, "https://github.com/google/material-design-icons"),
        Part("LiteRT（顔の点を読む）", "$APACHE。中に Eigen を含む", "https://github.com/google-ai-edge/LiteRT"),
        Part("Eigen（LiteRT の中）", "Mozilla Public License 2.0。変えずに使っています。ソースはここから", "https://gitlab.com/libeigen/eigen"),
        Part("MediaPipe（顔のモデル）", APACHE, "https://github.com/google-ai-edge/mediapipe"),
        Part("Google Play 開発者サービス（ログイン）", "Android ソフトウェア開発キット ライセンス", "https://developer.android.com/studio/terms"),
    )
}
