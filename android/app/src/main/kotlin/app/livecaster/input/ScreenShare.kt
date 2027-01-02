package app.livecaster.input

import android.content.Context
import android.content.Intent
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCodec
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.scene.TextStyle
import app.livecaster.core.scene.setLayerVisible
import app.livecaster.core.scene.updateLayer
import app.livecaster.media.LiveEngine
import app.livecaster.media.input.FeedInput
import app.livecaster.media.input.screen.ScreenFeed
import app.livecaster.scene.SceneRepository
import app.livecaster.scene.SceneUpdate
import app.livecaster.scene.camera
import app.livecaster.scene.newId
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
    /** 途中で待機の絵か、カメラの場面に替えている。音も出さない。 */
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
    /** 場面を替えるところを包む。映すカメラが前後で替わったら、手の設定を戻してもらう。 */
    private val switching: suspend (suspend () -> Unit) -> Unit = { it() },
) {
    private val current = MutableStateFlow(ScreenShareState())
    val state: StateFlow<ScreenShareState> = current.asStateFlow()
    private val session = MutableStateFlow<ScreenCapture.Session?>(null)

    /** 写し始める前の場面。やめたら戻す。 */
    private var sceneBefore: String? = null

    /** どの配信（始めた時刻）で許可を尋ねたか。画面を閉じて開き直しても忘れないように、ここで持つ。 */
    @Volatile
    var askedAt: Long? = null

    init {
        scope.launch {
            combine(session, scene.map { it.showsFeed(FeedSource.SCREEN) }) { open, shown -> open.takeIf { shown } }
                .distinctUntilChanged()
                .collect { engine.setFeed(FeedSource.SCREEN, it) }
        }
        scope.launch {
            combine(current.map { it.running }, scenes.collection.map { all -> all.active.screenLayer?.visible != true }) { running, hidden -> running && hidden }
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
        // 画面を映しているあいだ、背面のカメラは机や床を写すだけになる。小窓には、あれば前面を使う。
        val facing = CameraFacing.FRONT.takeIf { front -> engine.capabilities.cameras.any { it.facing == front } } ?: before.camera?.facing
        switching { scenes.update { it.withScreenScene(facing) } }
    }

    /**
     * カメラの場面に替える。画面を写していても、やめずに場面から外すだけにする。
     * OS の許可は1回で1度しか使えないので、やめると、画面に戻すたびに尋ね直すことになるため。
     */
    suspend fun useCamera(facing: CameraFacing) {
        val back = sceneBefore
        switching {
            if (scenes.update { it.withCameraScene(facing, back) } != SceneUpdate.REJECTED) sceneBefore = null
        }
    }

    /** 途中で待機の絵に替える・戻す。カメラの場面を映しているときは、画面の場面に戻す。 */
    fun hide(on: Boolean) {
        scope.launch {
            if (!on && scenes.collection.value.active.screenLayer == null) return@launch useScene()
            scenes.update { all -> all.active.screenLayer?.let { all.withScene(all.active.setLayerVisible(it.id, !on)) } ?: all }
        }
    }

    fun stop() {
        scope.launch {
            end(interrupted = false)
            val back = sceneBefore ?: return@launch
            sceneBefore = null
            switching {
                scenes.update { all ->
                    val scene = all.scenes.firstOrNull { it.id == back }
                    if (all.active.screenLayer != null && scene?.orientation == all.active.orientation) all.copy(activeSceneId = back) else all
                }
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

/** 配信の主に映すもの。 */
enum class VideoSource { BACK, FRONT, SCREEN }

/** いまの場面が主に映すもの。カメラも画面も置いていなければ null。 */
val Scene.videoSource: VideoSource?
    get() = if (screenLayer != null) {
        VideoSource.SCREEN
    } else {
        when (camera?.facing) {
            CameraFacing.BACK -> VideoSource.BACK
            CameraFacing.FRONT -> VideoSource.FRONT
            null -> null
        }
    }

/**
 * カメラを映す場面にして、[facing] の側を映す。いまの場面が画面の配信なら、[preferred]（画面にする前の場面）へ戻る。
 * それが無ければ、同じ向きのほかの場面を、それも無ければ作って使う。
 */
fun SceneCollection.withCameraScene(facing: CameraFacing, preferred: String? = null): SceneCollection {
    val now = active
    fun Scene.usable() = orientation == now.orientation && screenLayer == null && camera != null
    val target = now.takeIf { it.usable() }
        ?: scenes.firstOrNull { it.id == preferred && it.usable() }
        ?: scenes.firstOrNull { it.usable() && it.id != opening?.sceneId }
        ?: Scene(id = newId(), name = "カメラ", orientation = now.orientation)
    val camera = checkNotNull(target.camera)
    return withScene(target.updateLayer(camera.id) { camera.copy(facing = facing, visible = true) }).copy(activeSceneId = target.id)
}

/** 画面を映しても、そのまま重ねておくもの。カメラと、画面を覆う映像は引き継がない。 */
private val Layer.isOverlay: Boolean
    get() = when (this) {
        is Layer.Image, is Layer.Text, is Layer.Clock, is Layer.PinnedComment, is Layer.Alert,
        is Layer.Widget, is Layer.Qr, is Layer.Comments, is Layer.Captions,
        -> true
        is Layer.Camera, is Layer.CameraPip, is Layer.Feed, is Layer.Playlist, is Layer.Drawing -> false
    }

/** カメラより手前に置いてあるもの。奥のものは、カメラの背景なので、ゲームの上には出さない。 */
private fun Scene.overlays(): List<Layer> {
    val camera = layers.indexOfFirst { it is Layer.Camera }
    return if (camera < 0) emptyList() else layers.drop(camera + 1).filter { it.isOverlay }
}

/**
 * 画面を出す場面にする。いまの場面に入っていればそのまま、別の場面にあればそれを、無ければ作って使う。
 * 作るときは、いまの場面に重ねてあるもの（コメント・通知・ウィジェットなど）を引き継ぐ。
 * カメラの小窓は、[window] のときだけ出して始める。前面のカメラを映していなかった人の顔を、黙って配信に出さないため。
 */
fun SceneCollection.withScreenScene(
    facing: CameraFacing? = null,
    window: Boolean = active.camera?.let { it.visible && it.facing == CameraFacing.FRONT } == true,
): SceneCollection {
    val now = active
    now.screenLayer?.let { return withScene(now.setLayerVisible(it.id, true)) }
    val existing = scenes.firstOrNull { it.orientation == now.orientation && it.screenLayer != null }
    if (existing != null) return withScene(existing.setLayerVisible(checkNotNull(existing.screenLayer).id, true)).copy(activeSceneId = existing.id)
    val created = screenScene(now.orientation, facing ?: now.camera?.facing ?: CameraFacing.FRONT, window, now.overlays(), taken = scenes.map { it.id }.toSet())
    return withScene(created).copy(activeSceneId = created.id)
}

private fun free(base: String, taken: Set<String>) = generateSequence(1) { it + 1 }.map { if (it == 1) base else "$base-$it" }.first { it !in taken }

private fun screenScene(orientation: Orientation, facing: CameraFacing, window: Boolean, overlays: List<Layer>, taken: Set<String>): Scene {
    val portrait = orientation == Orientation.PORTRAIT
    val used = overlays.map { it.id }.toSet()
    val base = listOf(
        // 画面が届いていないあいだだけ見える、待機の絵。
        Layer.Text(
            id = free("waiting", used),
            frame = if (portrait) Frame(0.1f, 0.44f, 0.8f, 0.12f) else Frame(0.2f, 0.4f, 0.6f, 0.2f),
            text = "しばらくお待ちください",
            style = TextStyle(align = TextStyle.Align.CENTER),
        ),
        Layer.Feed(id = free("screen", used), source = FeedSource.SCREEN),
        Layer.Camera(
            id = free("camera", used),
            facing = facing,
            visible = window,
            frame = if (portrait) Frame(0.68f, 0.06f, 0.27f, 0.2f) else Frame(0.82f, 0.05f, 0.15f, 0.36f),
        ),
    )
    return Scene(
        id = free(if (portrait) "screen-portrait" else "screen-landscape", taken),
        name = "画面の配信",
        orientation = orientation,
        layers = base + overlays.take(SceneCodec.MAX_LAYERS - base.size),
    )
}
