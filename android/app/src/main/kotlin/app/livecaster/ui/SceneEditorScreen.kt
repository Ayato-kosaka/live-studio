package app.livecaster.ui

import android.graphics.BitmapFactory
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateRotation
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.remote.Feature
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCodec
import app.livecaster.core.scene.Stroke
import app.livecaster.core.scene.TextStyle
import app.livecaster.core.scene.bringForward
import app.livecaster.core.scene.layer
import app.livecaster.core.scene.moveLayer
import app.livecaster.core.scene.removeLayer
import app.livecaster.core.scene.rotateLayer
import app.livecaster.core.scene.scaleLayer
import app.livecaster.core.scene.sendBackward
import app.livecaster.core.scene.setLayerLocked
import app.livecaster.core.scene.setLayerOpacity
import app.livecaster.core.scene.setLayerVisible
import app.livecaster.core.scene.updateLayer
import app.livecaster.input.SpeechSupport
import app.livecaster.input.captions
import app.livecaster.input.newCaptions
import app.livecaster.scene.pip
import app.livecaster.scene.snapped
import app.livecaster.scene.style
import app.livecaster.scene.withFrame
import app.livecaster.scene.withPip
import app.livecaster.scene.withStyle
import app.livecaster.store.AssetKind
import app.livecaster.store.AssetStore
import app.livecaster.ui.icons.AppIcons
import kotlin.math.cos
import kotlin.math.sin

/** 場面の編集（F-06）。「保存」するまで配信には出ない。 */
@Composable
fun SceneEditorScreen(model: AppViewModel) {
    val draft = model.editor
    val scene = draft.scene ?: return
    // ウィジェットの URL は、知られると投げ銭の通知をまねされる。
    HideWhileSharing(model)
    var leaving by rememberSaveable { mutableStateOf(false) }
    val leave = { if (draft.isChanged) leaving = true else model.back() }
    var drawing by rememberSaveable { mutableStateOf(false) }
    val tools = rememberDrawTools()
    val sheet = scene.layers.firstNotNullOfOrNull { it as? Layer.Drawing }?.takeIf { drawing }
    fun redraw(strokes: List<Stroke>) {
        if (sheet != null) draft.change { it.updateLayer(sheet.id) { l -> (l as Layer.Drawing).copy(strokes = strokes) } }
    }
    BackHandler {
        when {
            drawing -> drawing = false
            draft.selectedId != null -> draft.select(null)
            else -> leave()
        }
    }

    Surface(Modifier.fillMaxSize(), color = Palette.Background, contentColor = Palette.Text) {
        Column(Modifier.windowInsetsPadding(WindowInsets.safeDrawing)) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp)) {
                IconButton(onClick = leave) { Icon(AppIcons.Close, contentDescription = "編集をやめる") }
                Text(scene.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(horizontal = 4.dp))
                IconButton(onClick = draft::undo, enabled = draft.canUndo) { Icon(AppIcons.Undo, contentDescription = "元に戻す") }
                TextButton(onClick = model::saveScene, enabled = draft.isChanged) {
                    Text("保存", style = MaterialTheme.typography.titleMedium)
                }
            }
            BoxWithConstraints(Modifier.weight(1f)) {
                val canvas: @Composable (Modifier) -> Unit = { modifier ->
                    Box(modifier.padding(horizontal = 16.dp, vertical = 6.dp), contentAlignment = Alignment.Center) {
                        if (sheet == null) {
                            EditorCanvas(draft, scene, model.graph.assets)
                        } else {
                            DrawingCanvas(scene, sheet, model.graph.assets, tools) { stroke ->
                                val strokes = (draft.scene?.layer(sheet.id) as? Layer.Drawing)?.strokes.orEmpty()
                                if (strokes.canAdd(stroke)) redraw(strokes + stroke) else model.say("これ以上は描けません。いくつか消してください")
                            }
                        }
                    }
                }
                val controls: @Composable (Modifier) -> Unit = { modifier ->
                    Column(
                        verticalArrangement = Arrangement.spacedBy(14.dp),
                        modifier = modifier
                            .clip(RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp))
                            .background(Palette.Surface)
                            .verticalScroll(rememberScrollState())
                            .padding(horizontal = 20.dp, vertical = 16.dp),
                    ) {
                        val selected = draft.selected
                        when {
                            sheet != null -> DrawToolbar(tools, sheet.strokes, ::redraw, onDone = { drawing = false })
                            selected == null -> LayerList(model, draft, scene, onDraw = { drawing = true })
                            else -> LayerControls(model, draft, selected, onDraw = { drawing = true })
                        }
                    }
                }
                if (maxWidth > maxHeight) {
                    Row { canvas(Modifier.weight(1f).fillMaxHeight()); controls(Modifier.weight(1f).fillMaxHeight()) }
                } else {
                    Column { canvas(Modifier.weight(1f).fillMaxWidth()); controls(Modifier.weight(1f).fillMaxWidth()) }
                }
            }
        }
    }
    if (leaving) {
        ConfirmDialog(
            "変更を捨てますか",
            confirm = "捨てる",
            dismiss = "編集を続ける",
            onConfirm = model::back,
            onDismiss = { leaving = false },
        )
    }
}

/** 場面の上に描く。ほかの貼り付けは、指で動かない。 */
@Composable
private fun DrawingCanvas(scene: Scene, sheet: Layer.Drawing, assets: AssetStore, tools: DrawTools, onDone: (Stroke) -> Unit) {
    val portrait = scene.orientation == Orientation.PORTRAIT
    Box(
        Modifier
            .then(if (portrait) Modifier.fillMaxHeight() else Modifier.fillMaxWidth())
            .aspectRatio(if (portrait) 9f / 16f else 16f / 9f, matchHeightConstraintsFirst = portrait)
            .clip(RoundedCornerShape(10.dp)),
    ) {
        SceneCanvas(remember(scene, sheet) { scene.copy(layers = scene.layers - sheet) }, assets, Modifier.fillMaxSize())
        DrawSurface(sheet.strokes, tools, onDone, Modifier.fillMaxSize())
    }
}

/** 触って選び、そのまま動かす。2本の指で大きさと傾きを変える。小さいものは、どこを触っても選んだものが動く。 */
@Composable
private fun EditorCanvas(draft: SceneDraft, scene: Scene, assets: AssetStore) {
    val current by rememberUpdatedState(scene)
    val portrait = scene.orientation == Orientation.PORTRAIT
    val name = draft.selected?.let(::layerName)
    SceneCanvas(
        scene,
        assets,
        Modifier
            .then(if (portrait) Modifier.fillMaxHeight() else Modifier.fillMaxWidth())
            .aspectRatio(if (portrait) 9f / 16f else 16f / 9f, matchHeightConstraintsFirst = portrait)
            .clip(RoundedCornerShape(10.dp))
            .semantics { contentDescription = if (name == null) "場面の見取り図" else "場面の見取り図。$name を選んでいます" }
            .pointerInput(scene.id) {
                awaitEachGesture {
                    val down = awaitFirstDown()
                    val hit = layerAt(current, down.position.x / size.width, down.position.y / size.height, size.width.toFloat() / size.height)
                    var moved = false
                    var travelled = Offset.Zero
                    do {
                        val event = awaitPointerEvent()
                        val pan = event.calculatePan()
                        val zoom = event.calculateZoom()
                        val rotation = event.calculateRotation()
                        travelled += pan
                        if (!moved && (travelled.getDistance() > viewConfiguration.touchSlop || zoom != 1f || rotation != 0f)) {
                            moved = true
                            if (draft.selectedId == null) draft.select(hit)
                        }
                        val target = draft.selected
                        if (moved && target != null && !target.locked) {
                            draft.change(group = "gesture") {
                                it.moveLayer(target.id, pan.x / size.width, pan.y / size.height).scaleLayer(target.id, zoom).rotateLayer(target.id, rotation)
                            }
                            event.changes.forEach { if (it.positionChanged()) it.consume() }
                        }
                    } while (event.changes.any { it.pressed })
                    if (moved) {
                        draft.selected?.let { target -> draft.change(group = "gesture") { it.updateLayer(target.id) { l -> l.withFrame(l.frame.snapped()) } } }
                        draft.endGroup()
                    } else {
                        draft.select(hit)
                    }
                }
            },
        selectedId = draft.selectedId,
    )
}

/** ([x], [y]) にあるいちばん手前のもの。背景として全面に敷いて固定したカメラは、選ばない。[aspect] は幅÷高さ。 */
internal fun layerAt(scene: Scene, x: Float, y: Float, aspect: Float): String? = scene.layers.lastOrNull { layer ->
    val frame = layer.frame
    if (!layer.visible || (layer.locked && layer is Layer.Camera)) return@lastOrNull false
    // 傾きは画面の上の長さで戻す（割合のままだと縦横で縮尺が違う）。
    val dx = (x - (frame.x + frame.width / 2)) * aspect
    val dy = y - (frame.y + frame.height / 2)
    val radians = Math.toRadians(-frame.rotationDeg.toDouble())
    val localX = dx * cos(radians) - dy * sin(radians)
    val localY = dx * sin(radians) + dy * cos(radians)
    // 細いものでも指で触れるように、最小の幅を持たせる。
    kotlin.math.abs(localX) <= maxOf(frame.width * aspect / 2, TOUCH) && kotlin.math.abs(localY) <= maxOf(frame.height / 2, TOUCH)
}?.id

private const val TOUCH = 0.03f

fun layerName(layer: Layer): String = when (layer) {
    is Layer.Camera -> "カメラ"
    is Layer.CameraPip -> "もう1つのカメラ"
    is Layer.Image -> "画像"
    is Layer.Text -> layer.text.replace('\n', ' ').ifBlank { "文字" }
    is Layer.Clock -> "時計"
    is Layer.PinnedComment -> "固定したコメント"
    is Layer.Alert -> "投げ銭の通知"
    is Layer.Widget -> "ウィジェット"
    is Layer.Feed -> when (layer.source) {
        FeedSource.EXTERNAL_CAMERA -> "外部カメラ"
        FeedSource.SCREEN -> "この端末の画面"
    }
    is Layer.Playlist -> "動画・曲"
    is Layer.Qr -> "QRコード"
    is Layer.Comments -> "コメント"
    is Layer.Captions -> "字幕"
    is Layer.Drawing -> "お絵描き"
}

fun layerIcon(layer: Layer): ImageVector = when (layer) {
    is Layer.Camera -> AppIcons.Videocam
    is Layer.CameraPip -> AppIcons.PictureInPictureAlt
    is Layer.Image -> AppIcons.Image
    is Layer.Text -> AppIcons.TextFields
    is Layer.Clock -> AppIcons.Schedule
    is Layer.PinnedComment -> AppIcons.PushPin
    is Layer.Alert -> AppIcons.Favorite
    is Layer.Widget -> AppIcons.Language
    is Layer.Feed -> when (layer.source) {
        FeedSource.EXTERNAL_CAMERA -> AppIcons.Videocam
        FeedSource.SCREEN -> AppIcons.StayCurrentPortrait
    }
    is Layer.Playlist -> AppIcons.PlaylistPlay
    is Layer.Qr -> AppIcons.QrCode2
    is Layer.Comments -> AppIcons.Forum
    is Layer.Captions -> AppIcons.TextFields
    is Layer.Drawing -> AppIcons.Draw
}

/** 何も選んでいないとき。足すものと、重なりの順（手前が上）。 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LayerList(model: AppViewModel, draft: SceneDraft, scene: Scene, onDraw: () -> Unit) {
    val remote by model.remote.collectAsStateWithLifecycle()
    val assets by model.assets.collectAsStateWithLifecycle()
    var widgetUrl by rememberSaveable { mutableStateOf(false) }
    var materials by rememberSaveable { mutableStateOf(false) }
    var qr by rememberSaveable { mutableStateOf(false) }
    var library by rememberSaveable { mutableStateOf<Set<AssetKind>?>(null) }
    val add: (Layer) -> Unit = { if (!draft.add(it)) model.say("これ以上は置けません") }
    val addImage: (String) -> Unit = { id -> add(NewLayers.image(id, imageRatio(model.graph.assets, id), scene.orientation)) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri: Uri? -> uri?.let { model.importImage(it, addImage) } }

    Text("足す", style = MaterialTheme.typography.labelLarge, color = Palette.Accent)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        AddButton(AppIcons.TextFields, "文字") { add(NewLayers.text("文字")) }
        AddButton(AppIcons.Image, "画像") { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
        if (remote.isOn(Feature.PLAYLIST) && scene.layers.none { it is Layer.Playlist }) {
            AddButton(AppIcons.PlaylistPlay, "動画・曲") { library = setOf(AssetKind.VIDEO, AssetKind.SOUND) }
        }
        if (assets.isNotEmpty()) AddButton(AppIcons.PhotoLibrary, "素材から") { library = ALL_KINDS }
        if (remote.materials.isNotEmpty()) AddButton(AppIcons.AutoAwesome, "配布の素材") { materials = !materials }
        if (remote.isOn(Feature.QR)) AddButton(AppIcons.QrCode2, "QRコード") { qr = true }
        if (remote.isOn(Feature.DRAWING)) {
            AddButton(AppIcons.Draw, "お絵描き") {
                if (scene.layers.none { it is Layer.Drawing }) add(NewLayers.drawing())
                if (draft.scene?.layers?.any { it is Layer.Drawing } == true) onDraw()
            }
        }
        AddButton(AppIcons.Schedule, "時計") { add(NewLayers.clock(scene.orientation)) }
        if (model.canSignIn || model.canReadPublicChat) {
            if (scene.layers.none { it is Layer.PinnedComment }) AddButton(AppIcons.PushPin, "固定コメント") { add(NewLayers.pinnedComment(scene.orientation)) }
            if (remote.isOn(Feature.COMMENT_OVERLAY) && scene.layers.none { it is Layer.Comments }) {
                AddButton(AppIcons.Forum, "流れるコメント") { add(NewLayers.comments(scene.orientation)) }
            }
            if (scene.layers.none { it is Layer.Alert }) AddButton(AppIcons.Favorite, "投げ銭の通知") { add(NewLayers.alert(scene.orientation)) }
        }
        if (remote.isOn(Feature.WIDGET)) {
            AddButton(AppIcons.Language, "ウィジェット") {
                if (scene.layers.count { it is Layer.Widget } >= SceneCodec.MAX_WIDGETS) {
                    model.say("ウィジェットは${SceneCodec.MAX_WIDGETS}枚までです")
                } else {
                    widgetUrl = true
                }
            }
        }
        if (model.capabilities.hasFrontAndBack && remote.isOn(Feature.DUAL_CAMERA) && scene.pip == null) {
            AddButton(AppIcons.PictureInPictureAlt, "もう1つのカメラ") { draft.change { it.withPip(true) } }
        }
        val captions by model.graph.captions.state.collectAsStateWithLifecycle()
        if (remote.isOn(Feature.CAPTIONS) && captions.support == SpeechSupport.READY && scene.captions == null) {
            AddButton(AppIcons.TextFields, "字幕") { add(newCaptions(scene.orientation)) }
        }
        if (remote.isOn(Feature.EXTERNAL_CAMERA) && scene.layers.none { it is Layer.Feed && it.source == FeedSource.EXTERNAL_CAMERA }) {
            AddButton(AppIcons.Videocam, "外部カメラ") { add(NewLayers.externalCamera(scene.orientation)) }
        }
    }
    LaunchedEffect(Unit) { model.graph.captions.check() }
    if (materials) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            remote.materials.forEach { material ->
                ChoiceChip(material.name, selected = false, onClick = {
                    materials = false
                    model.importMaterial(material, addImage)
                })
            }
        }
    }
    Text("重なり（上が手前）", style = MaterialTheme.typography.labelLarge, color = Palette.Accent)
    scene.layers.asReversed().forEach { layer ->
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .clickable(role = Role.Button, onClickLabel = "選ぶ") { draft.select(layer.id) }
                .heightIn(min = 52.dp),
        ) {
            Icon(layerIcon(layer), contentDescription = null, tint = Palette.TextMuted, modifier = Modifier.size(22.dp))
            Text(
                layerName(layer),
                style = MaterialTheme.typography.bodyLarge,
                color = if (layer.visible) Palette.Text else Palette.TextMuted,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f).padding(horizontal = 14.dp),
            )
            if (layer.locked) Icon(AppIcons.Lock, contentDescription = "動かないようにしています", tint = Palette.TextMuted, modifier = Modifier.size(18.dp))
            IconButton(onClick = { draft.change { it.setLayerVisible(layer.id, !layer.visible) } }) {
                Icon(
                    if (layer.visible) AppIcons.Visibility else AppIcons.VisibilityOff,
                    contentDescription = if (layer.visible) "${layerName(layer)}を隠す" else "${layerName(layer)}を出す",
                )
            }
        }
    }
    if (qr) QrDialog("", onDismiss = { qr = false }) { add(NewLayers.qr(it, scene.orientation)) }
    library?.let { kinds ->
        AssetDialog(model, kinds, onDismiss = { library = null }) { asset ->
            val playlist = draft.scene?.layers?.firstNotNullOfOrNull { it as? Layer.Playlist }
            when {
                asset.kind == AssetKind.IMAGE || asset.kind == AssetKind.MOTION -> addImage(asset.id)
                !remote.isOn(Feature.PLAYLIST) -> model.say("いまは使えません")
                playlist == null -> add(NewLayers.playlist(listOf(asset.id), scene.orientation))
                playlist.assetIds.size >= SceneCodec.MAX_PLAYLIST_ITEMS -> model.say("これ以上は足せません")
                else -> {
                    draft.change { it.updateLayer(playlist.id) { l -> (l as Layer.Playlist).copy(assetIds = l.assetIds + asset.id) } }
                    draft.select(playlist.id)
                }
            }
        }
    }
    if (widgetUrl) WidgetDialog(initial = "", onDismiss = { widgetUrl = false }) { add(NewLayers.widget(it, scene.orientation)) }
}

@Composable
private fun AddButton(icon: ImageVector, text: String, onClick: () -> Unit) = SecondaryButton(text, icon = icon, onClick = onClick)

private fun imageRatio(assets: AssetStore, id: String): Float {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    assets.file(id)?.let { BitmapFactory.decodeFile(it.path, bounds) }
    return if (bounds.outWidth > 0 && bounds.outHeight > 0) bounds.outWidth.toFloat() / bounds.outHeight else 1f
}

/** 選んだものの設定。 */
@Composable
private fun LayerControls(model: AppViewModel, draft: SceneDraft, layer: Layer, onDraw: () -> Unit) {
    fun edit(group: String? = null, change: (Layer) -> Layer) = draft.change(group?.let { "$it:${layer.id}" }) { it.updateLayer(layer.id, change) }

    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(layerIcon(layer), contentDescription = null, tint = Palette.Accent, modifier = Modifier.size(22.dp))
        Text(layerName(layer), style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(horizontal = 10.dp))
        IconButton(onClick = { draft.select(null) }) { Icon(AppIcons.Close, contentDescription = "選ぶのをやめる") }
    }
    Row {
        ToolButton(AppIcons.KeyboardArrowUp, "手前へ", onClick = { draft.change { it.bringForward(layer.id) } }, modifier = Modifier.weight(1f))
        ToolButton(AppIcons.KeyboardArrowDown, "奥へ", onClick = { draft.change { it.sendBackward(layer.id) } }, modifier = Modifier.weight(1f))
        ToolButton(
            if (layer.locked) AppIcons.Lock else AppIcons.LockOpen,
            if (layer.locked) "固定中" else "固定",
            onClick = { draft.change { it.setLayerLocked(layer.id, !layer.locked) } },
            active = layer.locked,
            state = if (layer.locked) "入" else "切",
            modifier = Modifier.weight(1f),
        )
        ToolButton(
            if (layer.visible) AppIcons.Visibility else AppIcons.VisibilityOff,
            if (layer.visible) "表示中" else "非表示",
            onClick = { draft.change { it.setLayerVisible(layer.id, !layer.visible) } },
            modifier = Modifier.weight(1f),
        )
        ToolButton(AppIcons.Delete, "消す", onClick = { draft.change { it.removeLayer(layer.id) } }, enabled = layer !is Layer.Camera, modifier = Modifier.weight(1f))
    }
    when (layer) {
        is Layer.Text -> {
            OutlinedTextField(
                layer.text,
                { value -> edit("text") { (it as Layer.Text).copy(text = value.take(MAX_TEXT)) } },
                label = { Text("文字") },
                maxLines = 4,
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth(),
            )
            if (model.isOn(Feature.MOTION)) MotionChoice(layer.motion) { motion -> edit { (it as Layer.Text).copy(motion = motion) } }
        }
        is Layer.Clock -> ClockControls(layer) { change -> edit { change(it as Layer.Clock) } }
        is Layer.Widget -> WidgetControls(layer) { change -> edit { change(it as Layer.Widget) } }
        is Layer.Alert -> AlertControls(model, layer) { group, change -> edit(group) { change(it as Layer.Alert) } }
        is Layer.PinnedComment -> {
            SwitchRow("名前も出す", layer.showAuthor, { on -> edit { (it as Layer.PinnedComment).copy(showAuthor = on) } }, horizontalPadding = 0.dp)
            HideAfter(layer.hideAfterMs) { ms -> edit { (it as Layer.PinnedComment).copy(hideAfterMs = ms) } }
        }
        is Layer.Playlist -> PlaylistControls(model, layer, { group, change -> edit(group) { change(it as Layer.Playlist) } }, onFinished = draft::endGroup)
        is Layer.Qr -> QrControls(layer) { change -> edit { change(it as Layer.Qr) } }
        is Layer.Comments -> CommentsControls(layer, { group, change -> edit(group) { change(it as Layer.Comments) } }, onFinished = draft::endGroup)
        is Layer.Drawing -> SecondaryButton("続きを描く", icon = AppIcons.Draw, onClick = onDraw, modifier = Modifier.fillMaxWidth())
        is Layer.CameraPip -> LabeledSlider("角の丸み", layer.cornerRadius, { value -> edit("corner") { (it as Layer.CameraPip).copy(cornerRadius = value) } }, onFinished = draft::endGroup)
        is Layer.Feed -> FeedControls(layer, onFinished = draft::endGroup) { group, change -> edit(group) { change(it as Layer.Feed) } }
        is Layer.Camera, is Layer.Image, is Layer.Captions -> Unit
    }
    layer.style?.let { style -> StyleControls(style, onFinished = draft::endGroup) { group, next -> edit(group) { it.withStyle(next) } } }
    if (layer !is Layer.Drawing && (layer !is Layer.Camera || layer.frame != Frame.FULL)) {
        val size = maxOf(layer.frame.width, layer.frame.height)
        LabeledSlider(
            "大きさ",
            size,
            { value -> draft.change("size:${layer.id}") { it.scaleLayer(layer.id, value / size) } },
            range = 0.05f..1.2f,
            enabled = !layer.locked,
            onFinished = draft::endGroup,
        )
        Places(enabled = !layer.locked) { x, y -> edit { it.withFrame(it.frame.placed(x, y)) } }
    }
    if (layer !is Layer.Camera) {
        LabeledSlider("濃さ", layer.opacity, { value -> draft.change("opacity:${layer.id}") { it.setLayerOpacity(layer.id, value) } }, range = 0.1f..1f, onFinished = draft::endGroup)
    }
}

private const val MAX_TEXT = 200

/** 端から少し離して置く。[x]・[y] は 0・1・2（左・中・右、上・中・下）。 */
internal fun Frame.placed(x: Int, y: Int): Frame = copy(
    x = listOf(EDGE, 0.5f - width / 2, 1f - width - EDGE)[x],
    y = listOf(EDGE, 0.5f - height / 2, 1f - height - EDGE)[y],
)

private const val EDGE = 0.04f

/** 指で細かく合わせなくても、9か所に置ける。 */
@Composable
private fun Places(enabled: Boolean, onPlace: (Int, Int) -> Unit) {
    val columns = listOf("左", "中央", "右")
    val rows = listOf("上", "中", "下")
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text("置く場所", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            rows.forEachIndexed { y, row ->
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    columns.forEachIndexed { x, column ->
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .size(width = 56.dp, height = 44.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .background(Palette.SurfaceHigh)
                                .clickable(enabled = enabled, role = Role.Button) { onPlace(x, y) }
                                .semantics { contentDescription = "${column}の$row" },
                        ) { Box(Modifier.size(10.dp).background(if (enabled) Palette.Accent else Palette.Outline, CircleShape)) }
                    }
                }
            }
        }
    }
}

internal val COLORS = listOf("#FFFFFFFF" to "白", "#FF111111" to "黒", "#FFFFC757" to "黄", "#FFFF6B6B" to "赤", "#FF74DDD6" to "水色", "#FFFF9CC8" to "桃")

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun StyleControls(style: TextStyle, onFinished: () -> Unit, onChange: (group: String?, TextStyle) -> Unit) {
    LabeledSlider("字の大きさ", style.size, { onChange("font", style.copy(size = it)) }, range = 0.02f..0.2f, valueText = "${Math.round(style.size * 1_000)}", onFinished = onFinished)
    Swatches("字の色", style.color) { onChange(null, style.copy(color = it ?: "#FFFFFFFF")) }
    Swatches("ふち", style.outlineColor, allowNone = true) { onChange(null, style.copy(outlineColor = it)) }
    // 下地は、後ろの映像が少し見える濃さにする。
    Swatches("下地", style.backgroundColor?.let { "#FF" + it.takeLast(6) }, allowNone = true) { onChange(null, style.copy(backgroundColor = it?.let { c -> "#B3" + c.takeLast(6) })) }
    Choice(TextStyle.Align.entries, style.align, { onChange(null, style.copy(align = it)) }) {
        when (it) {
            TextStyle.Align.LEFT -> "左寄せ"
            TextStyle.Align.CENTER -> "中央"
            TextStyle.Align.RIGHT -> "右寄せ"
        }
    }
    SwitchRow("太字", style.bold, { onChange(null, style.copy(bold = it)) }, horizontalPadding = 0.dp)
}

@Composable
private fun Swatches(label: String, value: String?, allowNone: Boolean = false, onPick: (String?) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(label, style = MaterialTheme.typography.bodyMedium)
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            if (allowNone) Swatch("${label}なし", on = value == null, color = null) { onPick(null) }
            COLORS.forEach { (color, name) -> Swatch("$label $name", on = color.equals(value, ignoreCase = true), color = argb(color)) { onPick(color) } }
        }
    }
}

@Composable
fun Swatch(label: String, on: Boolean, color: Color?, onClick: () -> Unit) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(44.dp)
            .clip(CircleShape)
            .clickable(role = Role.RadioButton, onClick = onClick)
            .then(if (on) Modifier.border(2.dp, Palette.Accent, CircleShape) else Modifier)
            .semantics {
                contentDescription = label
                selected = on
            },
    ) {
        Box(Modifier.size(30.dp).clip(CircleShape).background(color ?: Color.Transparent).border(1.dp, Palette.Outline, CircleShape), contentAlignment = Alignment.Center) {
            if (color == null) Icon(AppIcons.Block, contentDescription = null, tint = Palette.TextMuted, modifier = Modifier.size(20.dp))
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ClockControls(layer: Layer.Clock, onChange: ((Layer.Clock) -> Layer.Clock) -> Unit) {
    val patterns = listOf("HH:mm", "HH:mm:ss", "M/d HH:mm", "yyyy/M/d (E) HH:mm")
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        patterns.forEach { pattern ->
            ChoiceChip(clockPreview(layer.copy(pattern = pattern)), selected = layer.pattern == pattern, onClick = { onChange { it.copy(pattern = pattern) } })
        }
    }
    Choice(listOf(null, "Asia/Tokyo"), layer.timeZone, { zone -> onChange { it.copy(timeZone = zone) } }) { if (it == null) "今いる場所の時刻" else "日本の時刻" }
}

@Composable
private fun WidgetControls(layer: Layer.Widget, onChange: ((Layer.Widget) -> Layer.Widget) -> Unit) {
    var editing by rememberSaveable { mutableStateOf(false) }
    Text(
        "投げ銭サービスの画面を出しています。URL はほかの人に見せないでください。",
        style = MaterialTheme.typography.bodyMedium,
        color = Palette.TextMuted,
    )
    SecondaryButton("URL を入れ直す", icon = AppIcons.Edit, onClick = { editing = true }, modifier = Modifier.fillMaxWidth())
    LabeledSlider(
        "動きのなめらかさ",
        layer.maxFps.toFloat(),
        { value -> onChange { it.copy(maxFps = Math.round(value)) } },
        range = 1f..SceneCodec.MAX_WIDGET_FPS.toFloat(),
        valueText = "毎秒${layer.maxFps}コマ",
    )
    if (editing) WidgetDialog(initial = "", onDismiss = { editing = false }) { url -> onChange { it.copy(url = url) } }
}

@Composable
private fun WidgetDialog(initial: String, onDismiss: () -> Unit, onDone: (String) -> Unit) {
    var url by rememberSaveable { mutableStateOf(initial) }
    val text = url.trim()
    val fine = text.startsWith("https://", ignoreCase = true) && text.length > "https://".length + 3 && text.none(Char::isWhitespace)
    androidx.compose.material3.AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Palette.Surface,
        title = { Text("ウィジェットの URL", style = MaterialTheme.typography.titleLarge) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("投げ銭サービスの「OBS 用の URL」を貼り付けてください。", style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted)
                OutlinedTextField(
                    url,
                    { url = it },
                    singleLine = true,
                    isError = text.isNotEmpty() && !fine,
                    supportingText = if (text.isNotEmpty() && !fine) {
                        { Text("https:// から始まる URL を入れてください") }
                    } else {
                        null
                    },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                )
            }
        },
        confirmButton = {
            TextButton(enabled = fine, onClick = {
                onDismiss()
                onDone(text)
            }) { Text("決める") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("やめる", color = Palette.Text) } },
    )
}

@Composable
private fun AlertControls(model: AppViewModel, layer: Layer.Alert, onChange: (group: String?, (Layer.Alert) -> Layer.Alert) -> Unit) {
    val image = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri: Uri? ->
        uri?.let { model.importImage(it) { id -> onChange(null) { a -> a.copy(imageAssetId = id) } } }
    }
    val sound = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        uri?.let { model.importSound(it) { id -> onChange(null) { a -> a.copy(soundAssetId = id) } } }
    }
    LabeledSlider(
        "出しておく長さ",
        layer.durationMs / 1_000f,
        { value -> onChange("duration") { it.copy(durationMs = Math.round(value) * 1_000L) } },
        range = 3f..20f,
        valueText = "${layer.durationMs / 1_000}秒",
    )
    SwitchRow("メンバー加入も知らせる", layer.showMembers, { on -> onChange(null) { it.copy(showMembers = on) } }, horizontalPadding = 0.dp)
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        SecondaryButton(
            if (layer.imageAssetId == null) "画像を選ぶ" else "画像を外す",
            icon = AppIcons.Image,
            onClick = {
                if (layer.imageAssetId == null) image.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) else onChange(null) { it.copy(imageAssetId = null) }
            },
            modifier = Modifier.weight(1f),
        )
        SecondaryButton(
            if (layer.soundAssetId == null) "音を選ぶ" else "音を外す",
            icon = AppIcons.MusicNote,
            onClick = { if (layer.soundAssetId == null) sound.launch(arrayOf("audio/*")) else onChange(null) { it.copy(soundAssetId = null) } },
            modifier = Modifier.weight(1f),
        )
    }
    if (layer.soundAssetId != null) {
        LabeledSlider("音の大きさ", layer.soundVolume, { value -> onChange("sound") { it.copy(soundVolume = value) } })
    }
}
