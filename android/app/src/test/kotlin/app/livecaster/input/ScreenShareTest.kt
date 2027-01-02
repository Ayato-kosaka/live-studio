package app.livecaster.input

import android.app.Activity
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.youtube.Secret
import app.livecaster.live.Stage
import app.livecaster.live.StartRequest
import app.livecaster.live.floating
import app.livecaster.scene.activeFor
import app.livecaster.scene.camera
import app.livecaster.scene.withScene
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
class ScreenShareTest {
    private suspend fun TestScope.live(): TestApp {
        val app = TestApp(backgroundScope, StandardTestDispatcher(testScheduler))
        app.graph.start()
        app.graph.keys.save(Secret("abcd-efgh-1234"))
        app.graph.controller.openPreview()
        runCurrent()
        app.graph.controller.start(StartRequest.StreamKey)
        runCurrent()
        assertEquals(Stage.LIVE, app.graph.controller.status.value.stage)
        return app
    }

    private val TestApp.share get() = graph.screenShare
    private val TestApp.scene get() = graph.scenes.collection.value.active
    private val TestApp.shownFeed get() = parts.engine.feeds[FeedSource.SCREEN]

    private suspend fun TestApp.share() = share.start(Activity.RESULT_OK, Intent(), withAudio = true)

    @Test
    fun 画面の下に待機の絵_上にカメラの小窓を置いて映す() = runTest {
        val app = live()
        val before = app.scene.id
        assertTrue(app.share())
        runCurrent()
        assertSame(app.screen.opened, app.shownFeed)
        assertEquals(listOf(Layer.Text::class, Layer.Feed::class, Layer.Camera::class), app.scene.layers.map { it::class })
        assertTrue(app.scene.layers.last().frame.width < 0.5f)

        app.share.stop()
        runCurrent()
        assertNull(app.shownFeed)
        assertTrue(app.screen.opened!!.closed)
        assertEquals(before, app.scene.id)
        assertEquals(Stage.LIVE, app.graph.controller.status.value.stage)
    }

    @Test
    fun 隠しているあいだは_映像も音もつながない() = runTest {
        val app = live()
        app.share()
        runCurrent()
        app.share.hide(true)
        runCurrent()
        assertNull(app.shownFeed)
        assertTrue(app.share.state.value.hidden)
        assertFalse(app.screen.opened!!.closed)
        app.share.hide(false)
        runCurrent()
        assertSame(app.screen.opened, app.shownFeed)
        assertFalse(app.share.state.value.hidden)
    }

    @Test
    fun 許可を取り消されたら_待機の絵のまま続ける() = runTest {
        val app = live()
        app.share()
        runCurrent()
        val shown = app.scene.id
        app.screen.opened!!.onStopped()
        runCurrent()
        assertNull(app.shownFeed)
        assertEquals(ScreenShareState(interrupted = true), app.share.state.value)
        // カメラだけの全面の場面には、勝手に戻さない。
        assertEquals(shown, app.scene.id)
        assertEquals(Stage.LIVE, app.graph.controller.status.value.stage)
        assertTrue(app.share())
        assertEquals(ScreenShareState(running = true), app.share.state.value)
    }

    @Test
    fun 断られたら何も変えない() = runTest {
        val app = live()
        val before = app.scene
        assertFalse(app.share.start(Activity.RESULT_CANCELED, Intent(), withAudio = true))
        app.foreground.screenAllowed = false
        assertFalse(app.share())
        runCurrent()
        assertEquals(before, app.scene)
        assertEquals(ScreenShareState(), app.share.state.value)
    }

    @Test
    fun 配信を終えたら写すのもやめる() = runTest {
        val app = live()
        app.share()
        runCurrent()
        app.graph.controller.end(completeBroadcast = true)
        runCurrent()
        assertTrue(app.screen.opened!!.closed)
        assertEquals(ScreenShareState(), app.share.state.value)
    }

    @Test
    fun カメラに替えても写したまま外し_許可を尋ね直さずに画面へ戻る() = runTest {
        val app = live()
        val before = app.scene.id
        app.share()
        runCurrent()
        val screen = app.scene.id
        app.share.useCamera(CameraFacing.BACK)
        runCurrent()
        assertEquals(before, app.scene.id)
        assertEquals(VideoSource.BACK, app.scene.videoSource)
        assertNull(app.shownFeed)
        assertFalse(app.screen.opened!!.closed)
        assertEquals(ScreenShareState(running = true, hidden = true), app.share.state.value)

        app.share.useScene()
        runCurrent()
        assertEquals(screen, app.scene.id)
        assertEquals(VideoSource.SCREEN, app.scene.videoSource)
        assertSame(app.screen.opened, app.shownFeed)
        assertFalse(app.share.state.value.hidden)

        // 浮かべたボタンの「画面を出す」でも戻れる。
        app.share.useCamera(CameraFacing.FRONT)
        runCurrent()
        assertEquals(VideoSource.FRONT, app.scene.videoSource)
        app.share.hide(false)
        runCurrent()
        assertSame(app.screen.opened, app.shownFeed)

        app.share.stop()
        runCurrent()
        assertEquals(before, app.scene.id)
    }

    @Test
    fun 重ねてあるコメントやウィジェットを_画面の上へ引き継ぐ() = runTest {
        val app = live()
        val widget = Layer.Widget(id = "screen", frame = Frame(0.1f, 0.1f, 0.3f, 0.2f), url = "https://example.com/goal")
        val comments = Layer.Comments(id = "camera-2", frame = Frame(0.04f, 0.67f, 0.7f, 0.22f))
        val background = Layer.Image(id = "back", frame = Frame.FULL, assetId = "a")
        app.graph.scenes.update { all ->
            all.withScene(all.active.copy(layers = listOf(background) + all.active.layers + listOf(widget, comments, Layer.Drawing(id = "line"))))
        }
        app.share()
        runCurrent()
        val layers = app.scene.layers
        assertEquals(listOf(Layer.Text::class, Layer.Feed::class, Layer.Camera::class, Layer.Widget::class, Layer.Comments::class), layers.map { it::class })
        assertEquals(listOf(widget, comments), layers.takeLast(2))
        assertEquals(layers.size, layers.map { it.id }.toSet().size)
        assertSame(app.screen.opened, app.shownFeed)
    }

    @Test
    fun 前面のカメラを映していなければ_小窓は隠して始める() {
        fun from(facing: CameraFacing) = SceneCollection(
            activeSceneId = "a",
            scenes = listOf(Scene(id = "a", name = "カメラだけ", layers = listOf(Layer.Camera(id = "camera", facing = facing)))),
        ).withScreenScene(CameraFacing.FRONT).active.camera
        assertEquals(false, from(CameraFacing.BACK)?.visible)
        assertEquals(true, from(CameraFacing.FRONT)?.visible)
    }

    @Test
    fun 向きを変えても_主に映すものは替わらない() {
        val camera = SceneCollection(activeSceneId = "a", scenes = listOf(Scene(id = "a", name = "カメラだけ")))
        val screen = camera.withScreenScene(CameraFacing.FRONT).activeFor(Orientation.LANDSCAPE)
        assertEquals(Orientation.LANDSCAPE, screen.active.orientation)
        assertEquals(VideoSource.SCREEN, screen.active.videoSource)
        // 画面からカメラへ戻す先も、横の場面として残る。
        assertEquals(VideoSource.BACK, screen.withCameraScene(CameraFacing.BACK).active.videoSource)
        assertEquals(VideoSource.SCREEN, screen.activeFor(Orientation.PORTRAIT).active.videoSource)
        // 横の場面が画面の配信だけでも、カメラの人を画面の配信へ移さない。
        val only = camera.copy(scenes = camera.scenes + screen.active)
        assertEquals(VideoSource.BACK, only.activeFor(Orientation.LANDSCAPE).active.videoSource)
    }

    @Test
    fun 浮かべたボタンで画面へ戻っても_背面で決めた倍率とライトを持ち込まない() = runTest {
        val app = live()
        app.share.useCamera(CameraFacing.FRONT)
        app.share()
        runCurrent()
        app.share.useCamera(CameraFacing.BACK)
        app.graph.controller.setZoom(3f)
        runCurrent()
        app.share.hide(false)
        runCurrent()
        assertEquals(CameraFacing.FRONT, app.scene.camera?.facing)
        assertEquals(1f, app.graph.controller.status.value.camera.zoom)
    }

    @Test
    fun 画面にする前の場面が分からなくても_カメラへ戻れる() {
        val screen = SceneCollection(activeSceneId = "a", scenes = listOf(Scene(id = "a", name = "カメラだけ"))).withScreenScene(CameraFacing.FRONT)
        val only = screen.copy(scenes = listOf(screen.active))
        val back = only.withCameraScene(CameraFacing.FRONT)
        assertEquals(VideoSource.FRONT, back.active.videoSource)
        assertEquals(2, back.scenes.size)
        // 2回押しても、場面は増えない。
        assertEquals(back, back.withCameraScene(CameraFacing.FRONT))
        // 向きの違う場面へは移らない。
        val landscape = screen.activeFor(Orientation.LANDSCAPE).withScreenScene().withCameraScene(CameraFacing.BACK)
        assertEquals(Orientation.LANDSCAPE, landscape.active.orientation)
        assertEquals(VideoSource.BACK, landscape.active.videoSource)
    }

    @Test
    fun 浮かべるコメントは_名前のあるものを新しいほうから数件だけ() {
        val author = ChatAuthor("c", "あや")
        val texts = (1..6).map { ChatEvent.Text("$it", it.toLong(), author, "こんにちは$it") }
        val member = ChatEvent.NewMember("m", 7, author, level = "")
        val shown = (texts + member + ChatEvent.Notice("n", 8, "お知らせ")).floating()
        assertEquals(listOf("こんにちは4", "こんにちは5", "こんにちは6", "メンバーになりました"), shown.map { it.text })
        assertEquals(listOf(false, false, false, true), shown.map { it.support })
    }

    @Test
    fun 向きごとに場面を1つだけ作る() = runTest {
        val app = live()
        app.share.useScene()
        val portrait = app.graph.scenes.collection.value
        assertEquals(portrait, portrait.withScreenScene())
        val landscape = portrait.activeFor(Orientation.LANDSCAPE).withScreenScene()
        assertEquals(Orientation.LANDSCAPE, landscape.active.orientation)
        assertEquals(1, landscape.scenes.count { it.orientation == Orientation.LANDSCAPE && it.screenLayer != null })
    }
}
