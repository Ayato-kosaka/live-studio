package app.livecaster.ui

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.SceneCodec
import app.livecaster.core.scene.TextMotion
import app.livecaster.store.AssetKind
import app.livecaster.ui.icons.AppIcons

/*
 * 貼り付けの種類ごとの設定（F-22〜F-26）。
 */

val ALL_KINDS = AssetKind.entries.toSet()

/** 順に流すもの。 */
@Composable
fun PlaylistControls(model: AppViewModel, layer: Layer.Playlist, onChange: (group: String?, (Layer.Playlist) -> Layer.Playlist) -> Unit, onFinished: () -> Unit) {
    val assets by model.assets.collectAsStateWithLifecycle()
    var adding by rememberSaveable { mutableStateOf(false) }
    layer.assetIds.forEachIndexed { at, id ->
        val asset = assets.firstOrNull { it.id == id }
        OrderedRow(
            name = asset?.let(::assetName) ?: "見つからない素材",
            onUp = if (at == 0) null else ({ onChange(null) { it.copy(assetIds = it.assetIds.moved(at, at - 1)) } }),
            // 空の並びは場面の決まりに合わないので、最後の1つは貼り付けごと消してもらう。
            onRemove = { if (layer.assetIds.size > 1) onChange(null) { it.copy(assetIds = it.assetIds.filterIndexed { i, _ -> i != at }) } else model.say("最後の1つは「消す」で外せます") },
            leading = { if (asset != null) AssetThumbnail(model.graph.assets, asset) },
        )
    }
    if (layer.assetIds.size < SceneCodec.MAX_PLAYLIST_ITEMS) {
        SecondaryButton("足す", icon = AppIcons.Add, onClick = { adding = true }, modifier = Modifier.fillMaxWidth())
    }
    SwitchRow("くり返す", layer.loop, { on -> onChange(null) { it.copy(loop = on) } }, horizontalPadding = 0.dp)
    LabeledSlider("音の大きさ", layer.volume, { v -> onChange("volume") { it.copy(volume = v) } }, onFinished = onFinished)
    LabeledSlider(
        "画像を出す長さ",
        layer.stillMs / 1_000f,
        { v -> onChange("still") { it.copy(stillMs = Math.round(v) * 1_000L) } },
        range = 2f..60f,
        valueText = "${layer.stillMs / 1_000}秒",
        onFinished = onFinished,
    )
    if (adding) {
        AssetDialog(model, ALL_KINDS, onDismiss = { adding = false }) { asset -> onChange(null) { it.copy(assetIds = it.assetIds + asset.id) } }
    }
}

/** 中身を入れる窓。URL でなくてもよい。 */
@Composable
fun QrDialog(initial: String, onDismiss: () -> Unit, onDone: (String) -> Unit) {
    var content by rememberSaveable { mutableStateOf(initial) }
    val text = content.trim()
    val tooLong = text.encodeToByteArray().size > SceneCodec.MAX_QR_BYTES
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Palette.Surface,
        title = { Text("QRコード", style = MaterialTheme.typography.titleLarge) },
        text = {
            OutlinedTextField(
                content,
                { content = it },
                label = { Text("URL か文字") },
                isError = tooLong,
                supportingText = if (tooLong) {
                    { Text("長すぎます。短くしてください") }
                } else {
                    null
                },
                maxLines = 4,
                shape = RoundedCornerShape(14.dp),
            )
        },
        confirmButton = {
            TextButton(enabled = text.isNotEmpty() && !tooLong, onClick = {
                onDismiss()
                onDone(text)
            }) { Text("決める") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("やめる", color = Palette.Text) } },
    )
}

@Composable
fun QrControls(layer: Layer.Qr, onChange: ((Layer.Qr) -> Layer.Qr) -> Unit) {
    var editing by rememberSaveable { mutableStateOf(false) }
    Text(layer.content, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted, maxLines = 3)
    SecondaryButton("中身を変える", icon = AppIcons.Edit, onClick = { editing = true }, modifier = Modifier.fillMaxWidth())
    if (editing) QrDialog(layer.content, onDismiss = { editing = false }) { text -> onChange { it.copy(content = text) } }
}

/** 流れるコメント（F-26）。 */
@Composable
fun CommentsControls(layer: Layer.Comments, onChange: (group: String?, (Layer.Comments) -> Layer.Comments) -> Unit, onFinished: () -> Unit) {
    LabeledSlider(
        "出す件数",
        layer.maxCount.toFloat(),
        { v -> onChange("count") { it.copy(maxCount = Math.round(v)) } },
        range = 1f..SceneCodec.MAX_COMMENTS.toFloat(),
        valueText = "${layer.maxCount}件",
        onFinished = onFinished,
    )
    HideAfter(layer.hideAfterMs) { ms -> onChange(null) { it.copy(hideAfterMs = ms) } }
    SwitchRow("名前も出す", layer.showAuthor, { on -> onChange(null) { it.copy(showAuthor = on) } }, horizontalPadding = 0.dp)
}

/** 出してから消すまで。 */
@Composable
fun HideAfter(value: Long?, onChange: (Long?) -> Unit) {
    Text("自動で消す", style = MaterialTheme.typography.bodyMedium)
    val options = remember(value) { (listOf(null, 10_000L, 30_000L, 60_000L) + value).distinct() }
    Choice(options, value, onChange) { if (it == null) "消さない" else "${it / 1_000}秒" }
}

@Composable
fun MotionChoice(motion: TextMotion, onChange: (TextMotion) -> Unit) {
    Text("動き", style = MaterialTheme.typography.bodyMedium)
    Choice(TextMotion.entries, motion, onChange) {
        when (it) {
            TextMotion.NONE -> "なし"
            TextMotion.SCROLL -> "流す"
            TextMotion.PULSE -> "明滅"
            TextMotion.BOUNCE -> "揺れる"
        }
    }
}
