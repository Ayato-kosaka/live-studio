package app.livecaster.ui

import android.graphics.Bitmap
import android.graphics.ImageDecoder
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.wrapContentSize
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle as UiTextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.times
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.qr.QrCode
import app.livecaster.core.remote.Feature
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Opening
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.scene.TextStyle
import app.livecaster.core.scene.duplicateScene
import app.livecaster.core.scene.removeScene
import app.livecaster.scene.MAX_SCENE_NAME
import app.livecaster.scene.activeFor
import app.livecaster.scene.newId
import app.livecaster.scene.withScene
import app.livecaster.store.AssetStore
import app.livecaster.ui.icons.AppIcons
import java.io.IOException
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** 場面の一覧（F-06）。 */
@Composable
fun ScenesScreen(model: AppViewModel) {
    val scenes by model.scenes.collectAsStateWithLifecycle()
    var orientation by rememberSaveable { mutableStateOf(scenes.active.orientation) }
    var naming by remember { mutableStateOf<Scene?>(null) }
    var adding by rememberSaveable { mutableStateOf(false) }
    var deleting by remember { mutableStateOf<Scene?>(null) }
    var opening by rememberSaveable { mutableStateOf<String?>(null) }
    val shown = scenes.scenes.filter { it.orientation == orientation }
    Page(
        title = "場面",
        onBack = model::back,
        bottom = { PrimaryButton("場面を足す", icon = AppIcons.Add, onClick = { adding = true }, modifier = Modifier.fillMaxWidth()) },
    ) {
        Column(Modifier.fillMaxSize()) {
            Choice(Orientation.entries, orientation, { orientation = it }, Modifier.padding(horizontal = 20.dp)) { "${orientationText(it)}の配信" }
            if (shown.isEmpty()) EmptyState(AppIcons.Dashboard, "${orientationText(orientation)}の場面はまだありません")
            LazyVerticalGrid(
                columns = GridCells.Adaptive(if (orientation == Orientation.PORTRAIT) 148.dp else 220.dp),
                contentPadding = PaddingValues(20.dp),
                horizontalArrangement = Arrangement.spacedBy(14.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp),
                modifier = Modifier.fillMaxSize(),
            ) {
                items(shown, key = { it.id }) { scene ->
                    SceneCard(
                        scene = scene,
                        assets = model.graph.assets,
                        active = scene.id == scenes.activeSceneId,
                        onSelect = {
                            if (scene.orientation == scenes.active.orientation) model.selectScene(scene.id) else model.say("配信の向きを変えると使えます")
                        },
                        onEdit = { model.edit(scene.id) },
                        onRename = { naming = scene },
                        onCopy = { model.changeScenes { it.duplicateScene(scene.id, newId(), "${scene.name} のコピー".take(MAX_SCENE_NAME)) } },
                        onDelete = { deleting = scene },
                        canDelete = scenes.scenes.size > 1,
                        opening = scenes.opening?.takeIf { it.sceneId == scene.id },
                        onOpening = if (model.isOn(Feature.PLAYLIST)) ({ opening = scene.id }) else null,
                    )
                }
            }
        }
    }
    if (adding) {
        NameDialog("新しい場面", "", onDismiss = { adding = false }) { model.addScene(it, orientation) }
    }
    naming?.let { scene ->
        NameDialog("名前を変える", scene.name, onDismiss = { naming = null }) { name -> model.changeScenes { it.withScene(scene.copy(name = name)) } }
    }
    opening?.let { id -> OpeningPanel(model, scenes, id, onClose = { opening = null }) }
    deleting?.let { scene ->
        ConfirmDialog(
            "「${scene.name}」を消しますか",
            body = "貼り付けたものも一緒に消えます。",
            confirm = "消す",
            // 使っていた場面を消したとき、いまの配信の向きの場面が残るようにする。
            onConfirm = { model.changeScenes { all -> all.removeScene(scene.id).activeFor(all.active.orientation) } },
            onDismiss = { deleting = null },
        )
    }
}

/** 配信の始めに流す長さ（F-22）。 */
@Composable
private fun OpeningPanel(model: AppViewModel, scenes: SceneCollection, sceneId: String, onClose: () -> Unit) {
    val now = scenes.opening?.takeIf { it.sceneId == sceneId }
    BottomPanel("オープニング", onClose) {
        Text("配信の始めにこの場面を映し、時間が来たら、使っている場面へ自動で移ります。", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
        val choose: (Opening?) -> Unit = { next ->
            model.changeScenes { it.copy(opening = next) }
            onClose()
        }
        OPENING_SECONDS.forEach { seconds ->
            ChoiceChip(durationText(seconds * 1_000L), selected = now?.durationMs == seconds * 1_000L, onClick = { choose(Opening(sceneId, seconds * 1_000L)) }, modifier = Modifier.fillMaxWidth())
        }
        if (now != null) SecondaryButton("オープニングをやめる", onClick = { choose(null) }, modifier = Modifier.fillMaxWidth())
    }
}

private val OPENING_SECONDS = listOf(10, 30, 60, 180, 300)

@Composable
private fun SceneCard(
    scene: Scene,
    assets: AssetStore,
    active: Boolean,
    canDelete: Boolean,
    onSelect: () -> Unit,
    onEdit: () -> Unit,
    onRename: () -> Unit,
    onCopy: () -> Unit,
    onDelete: () -> Unit,
    opening: Opening?,
    onOpening: (() -> Unit)?,
) {
    var menu by remember { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        SceneCanvas(
            scene,
            assets,
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(16.dp))
                .border(if (active) 3.dp else 1.dp, if (active) Palette.Accent else Palette.Outline, RoundedCornerShape(16.dp))
                .selectable(selected = active, role = Role.RadioButton, onClick = onSelect)
                .semantics { contentDescription = scene.name },
        )
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(scene.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (active) Text("使っています", style = MaterialTheme.typography.labelMedium, color = Palette.Accent)
                if (opening != null) Text("オープニング ${durationText(opening.durationMs)}", style = MaterialTheme.typography.labelMedium, color = Palette.Accent)
            }
            Box {
                IconButton(onClick = { menu = true }) { Icon(AppIcons.MoreHoriz, contentDescription = "${scene.name}の操作") }
                DropdownMenu(menu, onDismissRequest = { menu = false }, containerColor = Palette.SurfaceHigh) {
                    @Composable
                    fun item(text: String, icon: ImageVector, enabled: Boolean = true, action: () -> Unit) = DropdownMenuItem(
                        text = { Text(text) },
                        leadingIcon = { Icon(icon, contentDescription = null) },
                        enabled = enabled,
                        onClick = {
                            menu = false
                            action()
                        },
                    )
                    item("編集", AppIcons.Edit, action = onEdit)
                    item("名前を変える", AppIcons.TextFields, action = onRename)
                    item("複製", AppIcons.ContentCopy, action = onCopy)
                    if (onOpening != null) item("オープニングにする", AppIcons.SkipNext, action = onOpening)
                    item("消す", AppIcons.Delete, enabled = canDelete, action = onDelete)
                }
            }
        }
    }
}

@Composable
fun NameDialog(title: String, initial: String, onDismiss: () -> Unit, onDone: (String) -> Unit) {
    var name by rememberSaveable { mutableStateOf(initial) }
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Palette.Surface,
        title = { Text(title, style = MaterialTheme.typography.titleLarge) },
        text = {
            OutlinedTextField(name, { name = it.replace("\n", "").take(MAX_SCENE_NAME) }, label = { Text("名前") }, singleLine = true)
        },
        confirmButton = {
            androidx.compose.material3.TextButton(
                enabled = name.isNotBlank(),
                onClick = {
                    onDismiss()
                    onDone(name.trim())
                },
            ) { Text("決める") }
        },
        dismissButton = { androidx.compose.material3.TextButton(onClick = onDismiss) { Text("やめる", color = Palette.Text) } },
    )
}

/** 場面の見取り図。一覧と編集で同じものを使う。実際の配信の絵は映像の側が描く。 */
@Composable
fun SceneCanvas(scene: Scene, assets: AssetStore, modifier: Modifier = Modifier, selectedId: String? = null) {
    val ratio = if (scene.orientation == Orientation.PORTRAIT) 9f / 16f else 16f / 9f
    BoxWithConstraints(modifier.aspectRatio(ratio).background(Color(0xFF05070A)).clipToBounds()) {
        val width = maxWidth
        val height = maxHeight
        val shortSide = minOf(width, height)
        scene.layers.forEach { layer ->
            if (!layer.visible && layer.id != selectedId) return@forEach
            val frame = layer.frame
            Box(
                Modifier
                    .offset(frame.x * width, frame.y * height)
                    // はみ出す大きさでも縮めない。
                    .wrapContentSize(Alignment.TopStart, unbounded = true)
                    .size(frame.width * width, frame.height * height)
                    .rotate(frame.rotationDeg)
                    .alpha(if (layer.visible) layer.opacity else 0.3f)
                    .then(if (layer.id == selectedId) Modifier.border(2.dp, Palette.Accent) else Modifier),
            ) { LayerSketch(layer, assets, shortSide) }
        }
    }
}

@Composable
private fun LayerSketch(layer: Layer, assets: AssetStore, shortSide: Dp) {
    when (layer) {
        is Layer.Camera -> Box(
            Modifier.fillMaxSize().background(Brush.verticalGradient(listOf(Color(0xFF3A4C5A), Color(0xFF1B262E)))),
            contentAlignment = Alignment.Center,
        ) { Icon(AppIcons.Videocam, contentDescription = null, tint = Color(0x55FFFFFF), modifier = Modifier.size(shortSide * 0.16f)) }
        is Layer.CameraPip -> Box(
            Modifier
                .fillMaxSize()
                .clip(RoundedCornerShape(percent = (layer.cornerRadius * 50).toInt()))
                .background(Brush.verticalGradient(listOf(Color(0xFF7B8D99), Color(0xFF46555F)))),
            contentAlignment = Alignment.Center,
        ) { Icon(AppIcons.Person, contentDescription = null, tint = Color(0x99FFFFFF), modifier = Modifier.size(shortSide * 0.12f)) }
        is Layer.Image -> {
            val bitmap by rememberAsset(assets, layer.assetId)
            bitmap?.let { Image(it, contentDescription = null, contentScale = ContentScale.Fit, modifier = Modifier.fillMaxSize()) }
        }
        is Layer.Text -> SketchText(layer.text, layer.style, shortSide)
        is Layer.Clock -> SketchText(clockPreview(layer), layer.style, shortSide)
        is Layer.PinnedComment -> SketchText(if (layer.showAuthor) "名前\n固定したコメント" else "固定したコメント", layer.style, shortSide)
        is Layer.Alert -> Box(Modifier.fillMaxSize().border(1.dp, Color(0x66FFC757), RoundedCornerShape(6.dp)), contentAlignment = Alignment.Center) {
            SketchText("投げ銭の通知", layer.style, shortSide)
        }
        is Layer.Comments -> SketchText("名前  コメント", layer.style, shortSide)
        is Layer.Captions -> SketchText("話した言葉", layer.style, shortSide)
        is Layer.Drawing -> Canvas(Modifier.fillMaxSize()) { layer.strokes.forEach { draw(it) } }
        is Layer.Qr -> {
            val code = remember(layer.content) { QrCode.of(layer.content) }
            // 配信に出る絵と同じく、まわりの余白まで描く。
            Canvas(Modifier.fillMaxSize()) {
                val side = minOf(size.width, size.height)
                val cell = side / (code.size + 2 * QrCode.QUIET)
                val left = (size.width - side) / 2
                val top = (size.height - side) / 2
                drawRect(argb(layer.backgroundColor), Offset(left, top), Size(side, side))
                for (y in 0 until code.size) {
                    for (x in 0 until code.size) {
                        if (code[x, y]) drawRect(argb(layer.color), Offset(left + (x + QrCode.QUIET) * cell, top + (y + QrCode.QUIET) * cell), Size(cell * 1.02f, cell * 1.02f))
                    }
                }
            }
        }
        is Layer.Widget, is Layer.Feed, is Layer.Playlist -> Box(
            Modifier.fillMaxSize().background(Color(0x3374DDD6), RoundedCornerShape(6.dp)).border(1.dp, Color(0x9974DDD6), RoundedCornerShape(6.dp)),
            contentAlignment = Alignment.Center,
        ) { Icon(layerIcon(layer), contentDescription = null, tint = Palette.Accent, modifier = Modifier.size(shortSide * 0.12f)) }
    }
}

@Composable
private fun SketchText(text: String, style: TextStyle, shortSide: Dp) {
    val size = with(LocalDensity.current) { (shortSide * style.size).toSp() }
    val base = UiTextStyle(
        fontSize = size,
        lineHeight = size * 1.25f,
        fontWeight = if (style.bold) FontWeight.Bold else FontWeight.Normal,
        textAlign = when (style.align) {
            TextStyle.Align.LEFT -> TextAlign.Left
            TextStyle.Align.CENTER -> TextAlign.Center
            TextStyle.Align.RIGHT -> TextAlign.Right
        },
    )
    Box(Modifier.fillMaxWidth().then(style.backgroundColor?.let { Modifier.background(argb(it)) } ?: Modifier)) {
        style.outlineColor?.let {
            val stroke = with(LocalDensity.current) { (shortSide * style.size * 0.12f).toPx() }
            Text(
                text,
                style = base.copy(drawStyle = androidx.compose.ui.graphics.drawscope.Stroke(stroke, join = androidx.compose.ui.graphics.StrokeJoin.Round)),
                color = argb(it),
                modifier = Modifier.fillMaxWidth(),
            )
        }
        Text(text, style = base, color = argb(style.color), modifier = Modifier.fillMaxWidth())
    }
}

/** `#AARRGGBB`。 */
fun argb(text: String): Color = Color(text.removePrefix("#").toLong(16).toInt())

fun clockPreview(layer: Layer.Clock, now: ZonedDateTime = ZonedDateTime.now()): String = try {
    val zone = layer.timeZone?.let(ZoneId::of) ?: ZoneId.systemDefault()
    DateTimeFormatter.ofPattern(layer.pattern, Locale.JAPAN).format(now.withZoneSameInstant(zone))
} catch (_: java.time.DateTimeException) {
    "--:--"
} catch (_: IllegalArgumentException) {
    "--:--"
}

@Composable
fun rememberAsset(assets: AssetStore, assetId: String) = produceState<ImageBitmap?>(null, assetId) {
    value = withContext(Dispatchers.IO) { assets.file(assetId)?.let { file -> decodeSmall(ImageDecoder.createSource(file)) } }?.asImageBitmap()
}

/** 見取り図に足りる大きさまで縮めて読む。 */
private fun decodeSmall(source: ImageDecoder.Source): Bitmap? = try {
    ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        val longest = maxOf(info.size.width, info.size.height)
        if (longest > SKETCH_PIXELS) {
            decoder.setTargetSize((info.size.width * SKETCH_PIXELS / longest).coerceAtLeast(1), (info.size.height * SKETCH_PIXELS / longest).coerceAtLeast(1))
        }
    }
} catch (_: IOException) {
    null
}

private const val SKETCH_PIXELS = 720
