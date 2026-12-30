package app.livecaster.ui

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneFormatException
import app.livecaster.core.scene.addLayer
import app.livecaster.core.scene.setLayerVisible
import app.livecaster.scene.newId

/** 編集中の場面。「保存」するまで、元の場面と配信には触れない。 */
class SceneDraft {
    private var original: Scene? = null
    private val undo = ArrayDeque<Scene>()
    private var lastGroup: String? = null

    var scene: Scene? by mutableStateOf(null)
        private set
    var selectedId: String? by mutableStateOf(null)
        private set
    var canUndo: Boolean by mutableStateOf(false)
        private set
    val isChanged: Boolean get() = scene != original
    val selected: Layer? get() = scene?.layers?.firstOrNull { it.id == selectedId }

    fun open(scene: Scene) {
        original = scene
        this.scene = scene
        selectedId = null
        undo.clear()
        canUndo = false
        lastGroup = null
    }

    fun select(id: String?) {
        selectedId = id
        lastGroup = null
    }

    /**
     * 変える。[group] が前と同じなら、続きの操作（指で動かしている途中など）として、1回の「元に戻す」にまとめる。
     */
    fun change(group: String? = null, transform: (Scene) -> Scene) {
        val before = scene ?: return
        val after = transform(before)
        if (after == before) return
        if (group == null || group != lastGroup) {
            undo.addLast(before)
            if (undo.size > MAX_UNDO) undo.removeFirst()
            canUndo = true
        }
        lastGroup = group
        scene = after
        if (after.layers.none { it.id == selectedId }) selectedId = null
    }

    /** 指を離した。次の操作は別の「元に戻す」になる。 */
    fun endGroup() {
        lastGroup = null
    }

    fun undo() {
        scene = undo.removeLastOrNull() ?: return
        canUndo = undo.isNotEmpty()
        lastGroup = null
        if (scene?.layers?.none { it.id == selectedId } == true) selectedId = null
    }

    /** 置ける数を超えるなど、場面の決まりに合わなければ false。 */
    fun add(layer: Layer): Boolean {
        try {
            change { it.addLayer(layer) }
        } catch (_: SceneFormatException) {
            return false
        }
        select(layer.id)
        return true
    }

    private companion object {
        const val MAX_UNDO = 50
    }
}

/** 新しく置くときの場所。人の顔と、YouTube の画面に重なる端を避ける。 */
object NewLayers {
    fun text(text: String) = Layer.Text(id = newId(), frame = Frame(0.08f, 0.14f, 0.84f, 0.1f), text = text)

    fun clock(orientation: Orientation) = Layer.Clock(
        id = newId(),
        frame = if (orientation == Orientation.PORTRAIT) Frame(0.06f, 0.06f, 0.3f, 0.06f) else Frame(0.03f, 0.05f, 0.16f, 0.1f),
    )

    fun pinnedComment(orientation: Orientation) = Layer.PinnedComment(
        id = newId(),
        frame = if (orientation == Orientation.PORTRAIT) Frame(0.06f, 0.6f, 0.88f, 0.14f) else Frame(0.04f, 0.7f, 0.56f, 0.2f),
    )

    fun alert(orientation: Orientation) = Layer.Alert(
        id = newId(),
        frame = if (orientation == Orientation.PORTRAIT) Frame(0.1f, 0.24f, 0.8f, 0.2f) else Frame(0.28f, 0.12f, 0.44f, 0.36f),
    )

    fun widget(url: String, orientation: Orientation) = Layer.Widget(
        id = newId(),
        // 既定のページの縦横比（800×600）に合わせる。
        frame = if (orientation == Orientation.PORTRAIT) Frame(0.15f, 0.2f, 0.7f, 0.295f) else Frame(0.34f, 0.1f, 0.32f, 0.427f),
        url = url,
    )

    /** 横長の映像に合わせた大きさ。 */
    fun externalCamera(orientation: Orientation) = Layer.Feed(
        id = newId(),
        frame = if (orientation == Orientation.PORTRAIT) Frame(0.05f, 0.12f, 0.9f, 0.285f) else Frame(0.52f, 0.05f, 0.45f, 0.45f),
        source = FeedSource.EXTERNAL_CAMERA,
        cornerRadius = 0.04f,
    )

    /** [ratio] は画像の幅÷高さ。 */
    fun image(assetId: String, ratio: Float, orientation: Orientation): Layer.Image {
        val screen = if (orientation == Orientation.PORTRAIT) 9f / 16f else 16f / 9f
        var width = 0.5f
        var height = width * screen / ratio
        if (height > 0.4f) {
            width *= 0.4f / height
            height = 0.4f
        }
        return Layer.Image(id = newId(), frame = Frame(0.5f - width / 2, 0.5f - height / 2, width, height), assetId = assetId)
    }
}

/** 固定したコメントの置き場所を足す。隠してあれば出す。 */
fun Scene.withPinnedComment(): Scene {
    val hidden = layers.firstNotNullOfOrNull { it as? Layer.PinnedComment }
    return if (hidden == null) {
        addLayer(NewLayers.pinnedComment(orientation))
    } else {
        setLayerVisible(hidden.id, true)
    }
}
