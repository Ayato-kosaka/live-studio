package app.livecaster.input

import android.content.Context
import android.content.Intent
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.scene.TextStyle
import app.livecaster.core.scene.setLayerVisible
import app.livecaster.media.LiveEngine
import app.livecaster.media.input.FeedInput
import app.livecaster.media.input.screen.ScreenFeed
import app.livecaster.scene.SceneRepository
import app.livecaster.scene.camera
import app.livecaster.scene.withScene
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** 端末の画面を開く口。試験では差し替える。 */
fun interface ScreenCapture {
    interface Session : FeedInput, AutoCloseable

    /** @return 許可が無い・OS に断られたら null。[onStopped] は、OS か利用者が止めたとき。 */
    fun open(resultCode: Int, data: Intent?, withAudio: Boolean, onStopped: () -> Unit): Session?
}

class AndroidScreenCapture(private val context: Context) : ScreenCapture {
    private class Opened(private val feed: ScreenFeed) : ScreenCapture.Session, FeedInput by feed {
        override fun close() = feed.close()
    }

    override fun open(resultCode: Int, data: Intent?, withAudio: Boolean, onStopped: () -> Unit): ScreenCapture.Session? =
        ScreenFeed.open(context, resultCode, data, withAudio, onStopped)?.let(::Opened)
}

data class ScreenShareState(
    /** 画面を写しているか。写していても、[hidden] のあいだは配信に出ない。 */
    val running: Boolean = false,
    /** 途中で待機の絵に替えている。音も出さない。 */
    val hidden: Boolean = false,
    /** 利用者がこのアプリの外から止めた・画面を閉じた。 */
    val interrupted: Boolean = false,
)

/**
 * この端末の画面の配信（F-20）。画面は配信中だけ写す。
 *
 * 止められても、配信は続く。場面はそのままにして、画面の下に置いた待機の文字とカメラの小窓を出す。
 * カメラだけの場面に自動で戻すと、写すつもりの無いものが全面に出ることがあるため。
 */
class ScreenShare(
    private val engine: LiveEngine,
    private val capture: ScreenCapture,
    private val scenes: SceneRepository,
    /** 前面サービスに、画面を写す種類を足す。OS に断られたら false。 */
    private val allowInForeground: suspend () -> Boolean,
    private val live: Flow<Boolean>,
    /** 配信に出している場面。 */
    scene: Flow<Scene>,
    private val scope: CoroutineScope,
) {
    private val current = MutableStateFlow(ScreenShareState())
    val state: StateFlow<ScreenShareState> = current.asStateFlow()
    private val session = MutableStateFlow<ScreenCapture.Session?>(null)

    /** 写し始める前の場面。やめたら戻す。 */
    private var sceneBefore: String? = null

    init {
        scope.launch {
            combine(session, scene.map { it.showsFeed(FeedSource.SCREEN) }) { open, shown -> open.takeIf { shown } }
                .distinctUntilChanged()
                .collect { engine.setFeed(FeedSource.SCREEN, it) }
        }
        scope.launch {
            combine(current.map { it.running }, scenes.collection.map { all -> all.active.screenLayer?.visible == false }) { running, hidden -> running && hidden }
                .distinctUntilChanged()
                .collect { hidden -> current.update { it.copy(hidden = hidden) } }
        }
        scope.launch {
            live.distinctUntilChanged().collect { if (!it) end(interrupted = false) }
        }
    }

    /** 許可の画面の結果を受けて写し始める。@return 始められたか。 */
    suspend fun start(resultCode: Int, data: Intent?, withAudio: Boolean): Boolean {
        if (data == null || session.value != null) return false
        if (!allowInForeground()) return false
        val opened = capture.open(resultCode, data, withAudio) {
            scope.launch { end(interrupted = true) }
        } ?: return false
        // 場面を替えているあいだに止められても気づけるように、先に覚える。
        session.value = opened
        current.value = ScreenShareState(running = true)
        useScene()
        return true
    }

    /** 待機の文字と画面とカメラの小窓の場面に替える。始める前から待機の絵を出しておくときにも使う。 */
    suspend fun useScene() {
        val before = scenes.collection.value.active
        if (before.screenLayer == null) sceneBefore = before.id
        scenes.update { it.withScreenScene() }
    }

    /** 途中で待機の絵に替える・戻す。 */
    fun hide(on: Boolean) {
        scope.launch {
            scenes.update { all -> all.active.screenLayer?.let { all.withScene(all.active.setLayerVisible(it.id, !on)) } ?: all }
        }
    }

    fun stop() {
        scope.launch {
            end(interrupted = false)
            val back = sceneBefore ?: return@launch
            sceneBefore = null
            scenes.update { all ->
                val scene = all.scenes.firstOrNull { it.id == back }
                if (all.active.screenLayer != null && scene?.orientation == all.active.orientation) all.copy(activeSceneId = back) else all
            }
        }
    }

    fun dismissInterrupted() = current.update { it.copy(interrupted = false) }

    private fun end(interrupted: Boolean) {
        val open = session.value ?: return
        // 先に外す。外す前に閉じると、閉じたものから読むことになる。
        engine.setFeed(FeedSource.SCREEN, null)
        session.value = null
        open.close()
        current.value = ScreenShareState(interrupted = interrupted)
    }
}

val Scene.screenLayer: Layer.Feed? get() = layers.firstNotNullOfOrNull { (it as? Layer.Feed)?.takeIf { feed -> feed.source == FeedSource.SCREEN } }

/** 画面を出す場面にする。いまの場面に入っていればそのまま、別の場面にあればそれを、無ければ作って使う。 */
fun SceneCollection.withScreenScene(): SceneCollection {
    val now = active
    now.screenLayer?.let { return withScene(now.setLayerVisible(it.id, true)) }
    val existing = scenes.firstOrNull { it.orientation == now.orientation && it.screenLayer != null }
    if (existing != null) return withScene(existing.setLayerVisible(checkNotNull(existing.screenLayer).id, true)).copy(activeSceneId = existing.id)
    val created = screenScene(now.orientation, now.camera?.facing ?: CameraFacing.FRONT, taken = scenes.map { it.id }.toSet())
    return withScene(created).copy(activeSceneId = created.id)
}

private fun screenScene(orientation: Orientation, facing: CameraFacing, taken: Set<String>): Scene {
    val portrait = orientation == Orientation.PORTRAIT
    val base = if (portrait) "screen-portrait" else "screen-landscape"
    return Scene(
        id = generateSequence(1) { it + 1 }.map { if (it == 1) base else "$base-$it" }.first { it !in taken },
        name = "画面の配信",
        orientation = orientation,
        layers = listOf(
            // 画面が届いていないあいだだけ見える、待機の絵。
            Layer.Text(
                id = "waiting",
                frame = if (portrait) Frame(0.1f, 0.44f, 0.8f, 0.12f) else Frame(0.2f, 0.4f, 0.6f, 0.2f),
                text = "しばらくお待ちください",
                style = TextStyle(align = TextStyle.Align.CENTER),
            ),
            Layer.Feed(id = "screen", source = FeedSource.SCREEN),
            Layer.Camera(
                id = "camera",
                facing = facing,
                frame = if (portrait) Frame(0.68f, 0.06f, 0.27f, 0.2f) else Frame(0.82f, 0.05f, 0.15f, 0.36f),
            ),
        ),
    )
}
