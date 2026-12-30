package app.livecaster.ui

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.scene.scenesUsing
import app.livecaster.store.Asset
import app.livecaster.store.AssetKind
import app.livecaster.store.AssetStore
import app.livecaster.ui.icons.AppIcons

private val ANY_MATERIAL = arrayOf("image/*", "video/*", "audio/*")

/** 取り込んだ素材の一覧（F-36）。 */
@Composable
fun LibraryScreen(model: AppViewModel) {
    val assets by model.assets.collectAsStateWithLifecycle()
    val scenes by model.scenes.collectAsStateWithLifecycle()
    val importing by model.importing.collectAsStateWithLifecycle()
    val settings by model.settings.collectAsStateWithLifecycle()
    var deleting by remember { mutableStateOf<Asset?>(null) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris: List<Uri> -> model.importMany(uris) { } }
    Page(
        "素材",
        model::back,
        bottom = { PrimaryButton(if (importing) "取り込んでいます" else "素材を足す", icon = AppIcons.Add, enabled = !importing, onClick = { picker.launch(ANY_MATERIAL) }, modifier = Modifier.fillMaxWidth()) },
    ) {
        if (assets.isEmpty()) {
            EmptyState(AppIcons.PhotoLibrary, "素材はまだありません", body = "画像・動画・曲を取り込んで、どの場面でも使えます。")
        } else {
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = 20.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                items(assets, key = { it.id }) { asset ->
                    val places = remember(scenes, settings, asset) { model.placesUsing(asset) }
                    AssetRow(model.graph.assets, asset, detail = if (places.isEmpty()) "使っていません" else "使用中: ${places.joinToString("・")}") {
                        IconButton(onClick = { deleting = asset }) { Icon(AppIcons.Delete, contentDescription = "${assetName(asset)}を消す") }
                    }
                }
            }
        }
    }
    deleting?.let { asset ->
        val places = model.placesUsing(asset)
        ConfirmDialog(
            "「${assetName(asset)}」を消しますか",
            confirm = "消す",
            body = if (places.isEmpty()) null else "「${places.joinToString("」「")}」で使っています。そこからも消えます。",
            onConfirm = { model.deleteAsset(asset) },
            onDismiss = { deleting = null },
        )
    }
}

/** 使っているところの名前。 */
private fun AppViewModel.placesUsing(asset: Asset): List<String> =
    scenes.value.scenesUsing(asset.id) + listOfNotNull("カメラを隠しているあいだの絵".takeIf { settings.value?.standbyImageId == asset.id })

/** 取り込んだ素材から選ぶ・新しく取り込む。どこから選ぶときも、この1枚を使う。 */
@Composable
fun AssetPanel(model: AppViewModel, kinds: Set<AssetKind>, onClose: () -> Unit, onPick: (Asset) -> Unit) {
    val all by model.assets.collectAsStateWithLifecycle()
    val importing by model.importing.collectAsStateWithLifecycle()
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris: List<Uri> -> model.importMany(uris) { } }
    BottomPanel("素材", onClose) {
        val types = buildList {
            if (AssetKind.IMAGE in kinds || AssetKind.MOTION in kinds) add("image/*")
            if (AssetKind.VIDEO in kinds) add("video/*")
            if (AssetKind.SOUND in kinds) add("audio/*")
        }
        SecondaryButton("端末から取り込む", icon = AppIcons.Add, enabled = !importing, onClick = { picker.launch(types.toTypedArray()) }, modifier = Modifier.fillMaxWidth())
        if (importing) LinearProgressIndicator(Modifier.fillMaxWidth(), color = Palette.Accent)
        all.filter { it.kind in kinds }.forEach { asset ->
            AssetRow(
                model.graph.assets,
                asset,
                Modifier.clip(RoundedCornerShape(12.dp)).clickable(role = Role.Button, onClickLabel = "使う") {
                    onClose()
                    onPick(asset)
                },
            )
        }
    }
}

@Composable
fun AssetRow(store: AssetStore, asset: Asset, modifier: Modifier = Modifier, detail: String? = null, trailing: @Composable () -> Unit = { }) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp), modifier = modifier.fillMaxWidth().heightIn(min = 64.dp)) {
        AssetThumbnail(store, asset)
        Column(Modifier.weight(1f)) {
            Text(assetName(asset), style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text("${kindText(asset.kind)}・${sizeText(asset.bytes)}", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
            if (detail != null) Text(detail, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        trailing()
    }
}

@Composable
fun AssetThumbnail(store: AssetStore, asset: Asset) {
    Box(Modifier.size(56.dp).clip(RoundedCornerShape(10.dp)).background(Palette.SurfaceHigh), contentAlignment = Alignment.Center) {
        val picture = if (asset.kind == AssetKind.IMAGE || asset.kind == AssetKind.MOTION) rememberAsset(store, asset.id).value else null
        if (picture != null) {
            Image(picture, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        } else {
            Icon(kindIcon(asset.kind), contentDescription = null, tint = Palette.TextMuted)
        }
    }
}

fun assetName(asset: Asset): String = asset.title.ifBlank { kindText(asset.kind) }

private fun kindText(kind: AssetKind) = when (kind) {
    AssetKind.IMAGE -> "画像"
    AssetKind.MOTION -> "動く画像"
    AssetKind.VIDEO -> "動画"
    AssetKind.SOUND -> "音"
}

private fun kindIcon(kind: AssetKind): ImageVector = when (kind) {
    AssetKind.IMAGE, AssetKind.MOTION -> AppIcons.Image
    AssetKind.VIDEO -> AppIcons.Videocam
    AssetKind.SOUND -> AppIcons.MusicNote
}

/** 板を重ねられない画面（場面の編集）から選ぶとき。 */
@Composable
fun AssetDialog(model: AppViewModel, kinds: Set<AssetKind>, onDismiss: () -> Unit, onPick: (Asset) -> Unit) {
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) { AssetPanel(model, kinds, onDismiss, onPick) }
}
