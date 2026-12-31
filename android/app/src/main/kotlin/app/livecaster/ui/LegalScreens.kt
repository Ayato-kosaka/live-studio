package app.livecaster.ui

import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import app.livecaster.R
import app.livecaster.legal.LegalBlock
import app.livecaster.legal.LegalDocument
import app.livecaster.legal.LegalKind
import app.livecaster.legal.OfficialPages
import app.livecaster.ui.icons.AppIcons

/** 使い始める前の同意（YouTube と両ストアの決まり）。戻る・外を押すは、同意にしない。 */
@Composable
fun ConsentScreen(model: AppViewModel, agreedVersion: Int) {
    val open = rememberLink(model)
    val legal = model.graph.legal
    Box(Modifier.fillMaxSize().safeDrawingPadding(), contentAlignment = Alignment.Center) {
        Column(Modifier.widthIn(max = 480.dp).fillMaxSize().padding(vertical = 16.dp)) {
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Text(
                    if (agreedVersion == 0) "使い始める前に\n確かめてください" else "プライバシーポリシーか\n利用規約が変わりました",
                    style = MaterialTheme.typography.headlineMedium,
                    modifier = Modifier.padding(horizontal = 24.dp).semantics { heading() },
                )
                if (agreedVersion > 0 && legal.changes.isNotEmpty()) Point(legal.changes)
                Point("カメラの映像とマイクの音を、この端末から YouTube へ送ります。画面を消しても、ほかのアプリを開いても、配信を終えるまで送り続けます。")
                Point("YouTube の API を使います。ログインすると、あなたのチャンネルの配信とコメントを、このアプリから操作できます。")
                Point("設定・配信の記録・録画は、この端末の中に残します。コメントのうち、投げ銭とメンバー加入だけは28日残します。")
                Column {
                    DocumentRows(model)
                    SettingRow("YouTube の利用規約", icon = AppIcons.OpenInNew, onClick = { open(OfficialPages.YOUTUBE_TERMS) })
                    SettingRow("Google のプライバシーポリシー", icon = AppIcons.OpenInNew, onClick = { open(OfficialPages.GOOGLE_PRIVACY) })
                }
            }
            Text(
                "プライバシーポリシーと利用規約に同意すると、YouTube の利用規約にも同意したことになります。",
                style = MaterialTheme.typography.bodyMedium,
                color = Palette.TextMuted,
                modifier = Modifier.padding(horizontal = 24.dp, vertical = 12.dp),
            )
            PrimaryButton("同意して始める", onClick = model::consent, modifier = Modifier.fillMaxWidth().padding(horizontal = 24.dp))
        }
    }
}

@Composable
private fun Point(text: String) = Row(Modifier.padding(horizontal = 24.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
    Text("・", style = MaterialTheme.typography.bodyLarge, color = Palette.Accent)
    Text(text, style = MaterialTheme.typography.bodyLarge)
}

@Composable
private fun DocumentRows(model: AppViewModel) = LegalDocument.entries.forEach {
    SettingRow(it.title, icon = AppIcons.Info, onClick = { model.open(Screen.Legal(it)) })
}

/** 設定の「このアプリ」に並べる、規約とプライバシーと、許可の取り消し方。 */
@Composable
fun LegalRows(model: AppViewModel) {
    val open = rememberLink(model)
    DocumentRows(model)
    SettingRow("YouTube の利用規約", icon = AppIcons.OpenInNew, onClick = { open(OfficialPages.YOUTUBE_TERMS) })
    SettingRow("Google のプライバシーポリシー", icon = AppIcons.OpenInNew, onClick = { open(OfficialPages.GOOGLE_PRIVACY) })
    SettingRow("許可の取り消し方", icon = AppIcons.Key, onClick = { model.open(Screen.Revoke) })
}

/** YouTube から受け取ったもの（コメント・配信枠・数）を出す画面に置く出所。押すと YouTube を開く。 */
@Composable
fun DevelopedWithYouTube(model: AppViewModel, modifier: Modifier = Modifier) {
    val open = rememberLink(model)
    Box(modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { YouTubeLogo("YouTube を開く") { open(OfficialPages.YOUTUBE) } }
}

/** 「developed with YouTube」のロゴ。決まりのとおり、形も色も変えない。まわりの余白も素材の中にある。文字の高さは約22dp（決まりは20px以上）。 */
@Composable
fun YouTubeLogo(action: String, modifier: Modifier = Modifier, onClick: () -> Unit) = Image(
    painterResource(R.drawable.developed_with_youtube),
    contentDescription = "developed with YouTube（$action）",
    modifier = modifier.size(width = 199.dp, height = 42.dp).clickable(role = Role.Button, onClick = onClick),
)

/** YouTube へ送るボタンのそばに必ず出す注意（YouTube API の利用規約 9.1。文は変えられない）。押すと、その規約を開く。 */
@Composable
fun UploadNotice(model: AppViewModel, button: String) {
    val open = rememberLink(model)
    Text(
        "「$button」を押すと、配信する内容が YouTube の利用規約（コミュニティ ガイドラインを含む。m.youtube.com/terms）に従っていると確約したことになります。ほかの人の著作権やプライバシーを侵害しないでください。",
        style = MaterialTheme.typography.bodySmall,
        color = Palette.TextMuted,
        modifier = Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = "YouTube の利用規約を開く") { open(OfficialPages.YOUTUBE_MOBILE_TERMS) },
    )
}

/** Google のログインのボタン。白い地・灰色の線・色の付いた「G」は、Google のブランドの決まり。 */
@Composable
fun GoogleSignInButton(onClick: () -> Unit, modifier: Modifier = Modifier) = Button(
    onClick = onClick,
    modifier = modifier.heightIn(min = 56.dp),
    shape = RoundedCornerShape(18.dp),
    colors = ButtonDefaults.buttonColors(containerColor = Color.White, contentColor = Color(0xFF1F1F1F)),
    border = BorderStroke(1.dp, Color(0xFF747775)),
) {
    Image(painterResource(R.drawable.google_g), contentDescription = null, modifier = Modifier.size(20.dp))
    Text("Google でログイン", style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(start = 10.dp))
}

/** 本文を端末の中から読む。 */
@Composable
fun LegalScreen(model: AppViewModel, document: LegalDocument) {
    val open = rememberLink(model)
    val legal = model.graph.legal
    val url = legal.url(document)
    Page(document.title, model::back) {
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(horizontal = 20.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            item {
                if (url == null) {
                    NoticeBar("公開前の案です。【 】は公開までに決まります。", tone = NoticeTone.INFO)
                } else {
                    SecondaryButton("公開のページを開く", icon = AppIcons.OpenInNew, onClick = { open(url) })
                }
            }
            items(legal.blocks(document).filter { it.kind != LegalKind.TITLE }) { LegalText(it, open) }
        }
    }
}

@Composable
private fun LegalText(block: LegalBlock, open: (String) -> Unit) {
    val text = buildAnnotatedString {
        if (block.kind == LegalKind.ITEM) append("・")
        block.spans.forEach { withStyle(SpanStyle(fontWeight = if (it.bold) FontWeight.Bold else null)) { append(it.text) } }
    }
    when (block.kind) {
        LegalKind.TITLE, LegalKind.HEADING -> Text(text, style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(top = 14.dp).semantics { heading() })
        LegalKind.SUBHEADING -> Text(text, style = MaterialTheme.typography.titleMedium, modifier = Modifier.padding(top = 6.dp))
        LegalKind.TEXT, LegalKind.ITEM -> Column {
            Text(text, style = MaterialTheme.typography.bodyMedium)
            // 文の中のリンクは指で押すには小さいので、下に並べる。
            block.spans.forEach { span ->
                span.url?.let { url ->
                    TextButton(onClick = { open(url) }) {
                        Icon(AppIcons.OpenInNew, contentDescription = null, modifier = Modifier.padding(end = 6.dp).size(16.dp))
                        Text(span.text)
                    }
                }
            }
        }
    }
}

/** 許可と同意を取り消す道。 */
@Composable
fun RevokeScreen(model: AppViewModel) {
    val context = LocalContext.current
    val open = rememberLink(model)
    Page("許可の取り消し方", model::back) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
            if (model.canSignIn) {
                SectionTitle("YouTube の操作")
                Body("「設定」の「YouTube からログアウト」で、このアプリへの許可も取り消し、この端末に残した YouTube の題・URL・数も消します。Google の設定からも、いつでも取り消せます。")
                SettingRow("Google の設定を開く", icon = AppIcons.OpenInNew, onClick = { open(OfficialPages.GOOGLE_PERMISSIONS) })
            }
            SectionTitle("カメラ・マイク・通知など")
            Body("端末の設定の「権限」で取り消せます。カメラとマイクの許可が無いと、配信できません。")
            SettingRow("端末の設定を開く", icon = AppIcons.OpenInNew, onClick = {
                context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)))
            })
            SectionTitle("プライバシーポリシーと利用規約への同意")
            Body("ログアウトしてからアンインストールすると、取り下げられます。端末の中のデータを消しても、YouTube にある配信とコメントは消えません。YouTube のアプリか YouTube Studio で消してください。")
            Spacer(Modifier.height(8.dp))
        }
    }
}

@Composable
private fun Body(text: String) =
    Text(text, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted, modifier = Modifier.padding(horizontal = 20.dp, vertical = 4.dp))

/** 外のページを開く。開けるアプリが無ければ知らせる。 */
@Composable
fun rememberLink(model: AppViewModel): (String) -> Unit {
    val context = LocalContext.current
    return { url -> if (!context.openLink(url)) model.say("開けるアプリがありません") }
}
