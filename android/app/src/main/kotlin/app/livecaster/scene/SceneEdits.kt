package app.livecaster.scene

import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.scene.TextStyle
import app.livecaster.core.scene.addLayer
import app.livecaster.core.scene.removeLayer
import app.livecaster.core.scene.setLayerVisible
import app.livecaster.core.scene.updateLayer
import app.livecaster.core.scene.usedAssetIds
import app.livecaster.input.screenLayer
import app.livecaster.input.withScreenScene
import java.util.UUID

/*
 * 画面から使う場面の操作のうち、`core.scene` の編集に無いもの。どれも元の値を変えず、新しい値を返す。
 */

fun newId(): String = UUID.randomUUID().toString().take(8)

val Scene.camera: Layer.Camera? get() = layers.firstNotNullOfOrNull { it as? Layer.Camera }
val Scene.pip: Layer.CameraPip? get() = layers.firstNotNullOfOrNull { it as? Layer.CameraPip }

fun Scene.flippedCamera(): Scene {
    val camera = camera ?: return this
    val other = if (camera.facing == CameraFacing.BACK) CameraFacing.FRONT else CameraFacing.BACK
    return updateLayer(camera.id) { camera.copy(facing = other) }
}

/** 前後同時の小窓を付け外しする。 */
fun Scene.withPip(on: Boolean): Scene {
    val current = pip
    return when {
        on && current == null -> addLayer(Layer.CameraPip(id = newId(), frame = defaultPipFrame(orientation)))
        on && current != null && !current.visible -> setLayerVisible(current.id, true)
        !on && current != null -> removeLayer(current.id)
        else -> this
    }
}

private fun defaultPipFrame(orientation: Orientation) = when (orientation) {
    // どちらも画面の上では縦横 3:4 に見える。
    Orientation.PORTRAIT -> Frame(x = 0.66f, y = 0.09f, width = 0.3f, height = 0.225f)
    Orientation.LANDSCAPE -> Frame(x = 0.8f, y = 0.05f, width = 0.17f, height = 0.4f)
}

fun Layer.withFrame(frame: Frame): Layer = when (this) {
    is Layer.Camera -> copy(frame = frame)
    is Layer.CameraPip -> copy(frame = frame)
    is Layer.Image -> copy(frame = frame)
    is Layer.Text -> copy(frame = frame)
    is Layer.Clock -> copy(frame = frame)
    is Layer.PinnedComment -> copy(frame = frame)
    is Layer.Alert -> copy(frame = frame)
    is Layer.Widget -> copy(frame = frame)
    is Layer.Feed -> copy(frame = frame)
    is Layer.Playlist -> copy(frame = frame)
    is Layer.Qr -> copy(frame = frame)
    is Layer.Comments -> copy(frame = frame)
    is Layer.Captions -> copy(frame = frame)
    is Layer.Drawing -> copy(frame = frame)
}

val Layer.style: TextStyle?
    get() = when (this) {
        is Layer.Text -> style
        is Layer.Clock -> style
        is Layer.PinnedComment -> style
        is Layer.Alert -> style
        is Layer.Comments -> style
        is Layer.Captions -> style
        else -> null
    }

fun Layer.withStyle(style: TextStyle): Layer = when (this) {
    is Layer.Text -> copy(style = style)
    is Layer.Clock -> copy(style = style)
    is Layer.PinnedComment -> copy(style = style)
    is Layer.Alert -> copy(style = style)
    is Layer.Comments -> copy(style = style)
    is Layer.Captions -> copy(style = style)
    else -> this
}

/** まっすぐ（0・90・180・270度）の近くに来たら吸い付ける。 */
fun Frame.snapped(): Frame {
    val nearest = Math.round(rotationDeg / 90f) * 90f
    return if (kotlin.math.abs(rotationDeg - nearest) < 4f) copy(rotationDeg = nearest % 360f) else this
}

fun SceneCollection.withScene(scene: Scene): SceneCollection =
    copy(scenes = if (scenes.any { it.id == scene.id }) scenes.map { if (it.id == scene.id) scene else it } else scenes + scene)

/**
 * [orientation] の場面を使う状態にする。無ければカメラだけの場面を作る。
 * 向きを変えただけで、画面の配信が全面のカメラに（またはその逆に）替わらないよう、主に映すものはそろえる。
 */
fun SceneCollection.activeFor(orientation: Orientation): SceneCollection {
    val now = active
    if (now.orientation == orientation) return this
    val screen = now.screenLayer != null
    val same = scenes.filter { it.orientation == orientation }
    same.firstOrNull { (it.screenLayer != null) == screen }?.let { return copy(activeSceneId = it.id) }
    if (screen) {
        val moved = same.firstOrNull()?.let { copy(activeSceneId = it.id) } ?: withCameraOnly(orientation, CameraFacing.BACK)
        return moved.withScreenScene(now.camera?.facing, window = now.camera?.visible == true)
    }
    return withCameraOnly(orientation, now.camera?.facing ?: CameraFacing.BACK)
}

private fun SceneCollection.withCameraOnly(orientation: Orientation, facing: CameraFacing): SceneCollection {
    val created = Scene(
        id = newId(),
        name = if (orientation == Orientation.PORTRAIT) "縦の場面" else "横の場面",
        orientation = orientation,
        layers = listOf(Layer.Camera(id = "camera", facing = facing)),
    )
    return copy(activeSceneId = created.id, scenes = scenes + created)
}

const val MAX_SCENE_NAME = 20

/**
 * 素材を、使っている全部の場面から外す。画像の貼り付けは貼り付けごと、並びと通知からはその1つだけ。
 * 並びが空になったら、並びの貼り付けも外す。
 */
fun SceneCollection.withoutAsset(assetId: String): SceneCollection = copy(
    scenes = scenes.map { scene ->
        scene.copy(
            layers = scene.layers.mapNotNull { layer ->
                when (layer) {
                    is Layer.Image -> layer.takeIf { it.assetId != assetId }
                    is Layer.Playlist -> layer.copy(assetIds = layer.assetIds.filter { it != assetId }).takeIf { it.assetIds.isNotEmpty() }
                    is Layer.Alert -> layer.copy(
                        imageAssetId = layer.imageAssetId.takeIf { it != assetId },
                        soundAssetId = layer.soundAssetId.takeIf { it != assetId },
                    )
                    else -> layer
                }
            },
        )
    },
)

/** [assetId] を使っている場面の名前。 */
fun SceneCollection.scenesUsing(assetId: String): List<String> =
    scenes.filter { assetId in SceneCollection(activeSceneId = it.id, scenes = listOf(it)).usedAssetIds() }.map { it.name }
