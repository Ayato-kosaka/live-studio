package app.livecaster.scene

import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.scene.TextStyle
import java.util.UUID

/** 場面の編集。どれも元の値を変えず、新しい値を返す。 */

fun newId(): String = UUID.randomUUID().toString().take(8)

val Scene.camera: Layer.Camera? get() = layers.firstNotNullOfOrNull { it as? Layer.Camera }
val Scene.pip: Layer.CameraPip? get() = layers.firstNotNullOfOrNull { it as? Layer.CameraPip }

fun Scene.withLayer(id: String, change: (Layer) -> Layer): Scene =
    copy(layers = layers.map { if (it.id == id) change(it) else it })

fun Scene.without(id: String): Scene = copy(layers = layers.filterNot { it.id == id })

/** 手前に置く。 */
fun Scene.plus(layer: Layer): Scene = copy(layers = layers + layer)

/** 重なり順を [steps] だけ手前（正）・奥（負）へ動かす。 */
fun Scene.reordered(id: String, steps: Int): Scene {
    val from = layers.indexOfFirst { it.id == id }
    if (from < 0) return this
    val to = (from + steps).coerceIn(0, layers.lastIndex)
    if (from == to) return this
    return copy(layers = layers.toMutableList().apply { add(to, removeAt(from)) })
}

fun Scene.flippedCamera(): Scene {
    val camera = camera ?: return this
    val other = if (camera.facing == CameraFacing.BACK) CameraFacing.FRONT else CameraFacing.BACK
    return withLayer(camera.id) { camera.copy(facing = other) }
}

/** 前後同時の小窓を付け外しする。 */
fun Scene.withPip(on: Boolean): Scene {
    val current = pip
    return when {
        on && current == null -> plus(Layer.CameraPip(id = newId(), frame = defaultPipFrame(orientation)))
        on && current != null && !current.visible -> withLayer(current.id) { current.copy(visible = true) }
        !on && current != null -> without(current.id)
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
}

fun Layer.withVisible(visible: Boolean): Layer = when (this) {
    is Layer.Camera -> copy(visible = visible)
    is Layer.CameraPip -> copy(visible = visible)
    is Layer.Image -> copy(visible = visible)
    is Layer.Text -> copy(visible = visible)
    is Layer.Clock -> copy(visible = visible)
    is Layer.PinnedComment -> copy(visible = visible)
    is Layer.Alert -> copy(visible = visible)
    is Layer.Widget -> copy(visible = visible)
}

fun Layer.withLocked(locked: Boolean): Layer = when (this) {
    is Layer.Camera -> copy(locked = locked)
    is Layer.CameraPip -> copy(locked = locked)
    is Layer.Image -> copy(locked = locked)
    is Layer.Text -> copy(locked = locked)
    is Layer.Clock -> copy(locked = locked)
    is Layer.PinnedComment -> copy(locked = locked)
    is Layer.Alert -> copy(locked = locked)
    is Layer.Widget -> copy(locked = locked)
}

fun Layer.withOpacity(opacity: Float): Layer = when (this) {
    is Layer.Camera -> copy(opacity = opacity)
    is Layer.CameraPip -> copy(opacity = opacity)
    is Layer.Image -> copy(opacity = opacity)
    is Layer.Text -> copy(opacity = opacity)
    is Layer.Clock -> copy(opacity = opacity)
    is Layer.PinnedComment -> copy(opacity = opacity)
    is Layer.Alert -> copy(opacity = opacity)
    is Layer.Widget -> copy(opacity = opacity)
}

val Layer.style: TextStyle?
    get() = when (this) {
        is Layer.Text -> style
        is Layer.Clock -> style
        is Layer.PinnedComment -> style
        is Layer.Alert -> style
        else -> null
    }

fun Layer.withStyle(style: TextStyle): Layer = when (this) {
    is Layer.Text -> copy(style = style)
    is Layer.Clock -> copy(style = style)
    is Layer.PinnedComment -> copy(style = style)
    is Layer.Alert -> copy(style = style)
    else -> this
}

/** 指で動かした結果。[dx]・[dy] は配信画面に対する割合、[zoom] は倍率、[rotation] は度。中心を保って拡大する。 */
fun Frame.transformed(dx: Float, dy: Float, zoom: Float, rotation: Float): Frame {
    val scale = zoom.coerceIn(MIN_SIDE / minOf(width, height).coerceAtLeast(0.001f), MAX_SIDE / maxOf(width, height))
    val newWidth = width * scale
    val newHeight = height * scale
    // 中心が画面の外へ出ると、つかめなくなって戻せない。
    val centerX = (x + width / 2 + dx).coerceIn(0f, 1f)
    val centerY = (y + height / 2 + dy).coerceIn(0f, 1f)
    return copy(
        x = centerX - newWidth / 2,
        y = centerY - newHeight / 2,
        width = newWidth,
        height = newHeight,
        rotationDeg = (rotationDeg + rotation).let { ((it % 360f) + 360f) % 360f },
    )
}

private const val MIN_SIDE = 0.04f
private const val MAX_SIDE = 2f

/** まっすぐ（0・90・180・270度）の近くに来たら吸い付ける。 */
fun Frame.snapped(): Frame {
    val nearest = Math.round(rotationDeg / 90f) * 90f
    return if (kotlin.math.abs(rotationDeg - nearest) < 4f) copy(rotationDeg = nearest % 360f) else this
}

fun SceneCollection.withScene(scene: Scene): SceneCollection =
    copy(scenes = if (scenes.any { it.id == scene.id }) scenes.map { if (it.id == scene.id) scene else it } else scenes + scene)

/** 最後の1つは消さない。使っている場面を消したら、同じ向きの場面に移る。 */
fun SceneCollection.withoutScene(id: String): SceneCollection {
    val removed = scenes.firstOrNull { it.id == id } ?: return this
    val rest = scenes - removed
    if (rest.isEmpty()) return this
    val active = if (activeSceneId == id) {
        (rest.firstOrNull { it.orientation == removed.orientation } ?: rest.first()).id
    } else {
        activeSceneId
    }
    return copy(activeSceneId = active, scenes = rest)
}

fun SceneCollection.duplicated(id: String): SceneCollection {
    val index = scenes.indexOfFirst { it.id == id }
    if (index < 0) return this
    val copy = scenes[index].let { it.copy(id = newId(), name = "${it.name} のコピー".take(MAX_SCENE_NAME)) }
    return copy(scenes = scenes.toMutableList().apply { add(index + 1, copy) })
}

/** [orientation] の場面を使う状態にする。無ければカメラだけの場面を作る。 */
fun SceneCollection.activeFor(orientation: Orientation): SceneCollection {
    if (active.orientation == orientation) return this
    scenes.firstOrNull { it.orientation == orientation }?.let { return copy(activeSceneId = it.id) }
    val created = Scene(
        id = newId(),
        name = if (orientation == Orientation.PORTRAIT) "縦の場面" else "横の場面",
        orientation = orientation,
        layers = listOf(Layer.Camera(id = "camera", facing = active.camera?.facing ?: CameraFacing.BACK)),
    )
    return copy(activeSceneId = created.id, scenes = scenes + created)
}

const val MAX_SCENE_NAME = 20
