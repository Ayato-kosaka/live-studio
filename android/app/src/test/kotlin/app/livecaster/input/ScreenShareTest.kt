package app.livecaster.input

import android.app.Activity
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.youtube.Secret
import app.livecaster.live.Stage
import app.livecaster.live.StartRequest
import app.livecaster.scene.activeFor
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
