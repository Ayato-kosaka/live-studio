package app.livecaster.input

import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.core.Clock
import app.livecaster.core.LiveCasterJson
import app.livecaster.core.companion.CompanionCommand
import app.livecaster.core.companion.CompanionStatus
import app.livecaster.core.net.LocalAddress
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.ReactionKind
import app.livecaster.core.scene.addLayer
import app.livecaster.core.youtube.Secret
import app.livecaster.live.Stage
import app.livecaster.live.StartRequest
import app.livecaster.scene.camera
import app.livecaster.scene.withScene
import app.livecaster.store.BgmChoice
import app.livecaster.store.BgmTrack
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 本物のソケットで、リモコンの画面の側から配信中の端末までをつなぐ。 */
@RunWith(AndroidJUnit4::class)
class CompanionTest {
    private val clock = object : Clock {
        override fun monotonicMs() = System.nanoTime() / 1_000_000

        override fun epochMs() = System.currentTimeMillis()
    }
    private val dispatcher = Dispatchers.Default.limitedParallelism(1)
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val app = TestApp(scope, dispatcher, clock = clock)
    private val visible = MutableStateFlow(true)
    private val remote = CompanionRemote(FakeRemoteNetwork, "手元の端末", visible, scope)

    private object FakeRemoteNetwork : LocalNetworks {
        override fun allowed() = true

        override fun addresses() = emptyList<LocalAddress>()
    }

    @After
    fun stop() = scope.cancel()

    private val desk get() = app.graph.companion
    private val controller get() = app.graph.controller

    private suspend fun until(what: String, condition: () -> Boolean) = try {
        withTimeout(15_000) { while (!condition()) delay(10) }
    } catch (e: TimeoutCancellationException) {
        throw AssertionError("$what: ${desk.state.value} ${remote.state.value}", e)
    }

    private suspend fun live() {
        app.graph.start()
        app.graph.keys.save(Secret("abcd-efgh-1234"))
        controller.openPreview()
        until("準備できない") { controller.status.value.stage == Stage.PREPARING && app.graph.scenes.collection.value.scenes.isNotEmpty() }
        controller.start(StartRequest.StreamKey)
        until("始まらない") { controller.status.value.stage == Stage.LIVE }
    }

    private suspend fun connect() {
        desk.turn(true)
        until("合言葉が出ない") { desk.state.value.code != null && desk.state.value.address != null }
        val shown = desk.state.value
        remote.connect("127.0.0.1", shown.address!!.substringAfter(':').toInt(), shown.code!!.code)
        until("つながらない") { remote.state.value.phase == CompanionRemoteState.Phase.CONNECTED }
    }

    private val seen: CompanionStatus get() = assertNotNull(remote.state.value.status)

    @Test
    fun つないで操作でき_切れても配信は変わらない() = runBlocking<Unit> {
        live()
        connect()
        assertTrue(seen.live)
        assertEquals(82, seen.batteryPercent)
        assertNull(desk.state.value.code)
        assertEquals(listOf("手元の端末"), desk.state.value.remotes)

        remote.send(CompanionCommand.MicMuted(true))
        until("消音にならない") { seen.micMuted }
        assertTrue(controller.status.value.micMuted)
        // 同じ頼みが2度届いても、逆にはならない。
        remote.send(CompanionCommand.MicMuted(true))
        remote.send(CompanionCommand.Zoom(1_000f))
        until("倍率が変わらない") { seen.zoom == controller.activeCamera()!!.maxZoom }
        assertTrue(controller.status.value.micMuted)

        remote.disconnect()
        until("切れたことが分からない") { desk.state.value.remotes.isEmpty() }
        assertEquals(Stage.LIVE, controller.status.value.stage)
        assertTrue(controller.status.value.micMuted)
    }

    @Test
    fun 画面を離れると切れ_戻ると合言葉なしでつなぎ直す() = runBlocking<Unit> {
        live()
        connect()
        visible.value = false
        until("切れない") { desk.state.value.remotes.isEmpty() }
        until("つなぎ直しに入らない") { remote.state.value.phase == CompanionRemoteState.Phase.RECONNECTING }
        visible.value = true
        until("戻らない") { remote.state.value.phase == CompanionRemoteState.Phase.CONNECTED }
        desk.disconnectAll()
        until("終わらない") { remote.state.value.problem == RemoteProblem.ENDED }
        assertEquals(CompanionRemoteState.Phase.OFF, remote.state.value.phase)
    }

    @Test
    fun 使っていないあいだは待ち受けない() = runBlocking<Unit> {
        app.graph.start()
        desk.turn(true)
        delay(300)
        assertNull(desk.state.value.address)
        controller.openPreview()
        until("待ち受けない") { desk.state.value.code != null }
        desk.turn(false)
        until("やめない") { desk.state.value == CompanionDeskState() }
    }

    @Test
    fun 許可が無ければ待ち受けず_もらえたら始める() = runBlocking<Unit> {
        app.network.allowed = false
        app.graph.start()
        controller.openPreview()
        desk.turn(true)
        delay(300)
        assertNull(desk.state.value.address)
        app.network.allowed = true
        app.graph.onLocalNetworkAllowed()
        until("待ち受けない") { desk.state.value.code != null }
    }

    @Test
    fun 秘密とコメントの中身は_様子に入れない() = runBlocking<Unit> {
        live()
        app.graph.scenes.update { all ->
            val widget = Layer.Widget(id = "w", frame = Frame(0.1f, 0.1f, 0.3f, 0.1f), url = "https://widget.example/?token=top-secret")
            all.withScene(all.active.addLayer(widget))
        }
        connect()
        until("貼り付けが届かない") { seen.layers.any { it.id == "w" } }
        val text = LiveCasterJson.encodeToString(CompanionStatus.serializer(), seen)
        assertFalse("top-secret" in text || "widget.example" in text || "abcd-efgh" in text, text)
        assertEquals("ウィジェット", seen.layers.single { it.id == "w" }.name)
        // 全面のカメラは、消せるものとして見せない。
        assertTrue(seen.layers.none { it.name == "カメラ" })
    }

    @Test
    fun 全部の頼みを受けられ_使えないものは捨てる() = runBlocking<Unit> {
        live()
        app.change { it.copy(bgm = BgmChoice(listOf(BgmTrack("content://a", "曲")), volume = 0.5f)) }
        val scenes = app.graph.scenes
        scenes.update { all -> all.withScene(all.active.addLayer(Layer.Clock(id = "clock", frame = Frame(0.1f, 0.1f, 0.3f, 0.1f)))) }
        scenes.update { all -> all.copy(scenes = all.scenes + all.active.copy(id = "wait", name = "待機")) }
        connect()
        val facing = scenes.collection.value.active.camera!!.facing
        remote.send(CompanionCommand.FrontCamera(facing != CameraFacing.FRONT))
        until("前後が変わらない") { scenes.collection.value.active.camera!!.facing != facing }
        remote.send(CompanionCommand.ShowLayer("clock", false))
        until("隠れない") { scenes.collection.value.active.layers.single { it.id == "clock" }.visible.not() }
        remote.send(CompanionCommand.BgmVolume(0f))
        until("音量が変わらない") { seen.bgmVolume == 0f }
        remote.send(CompanionCommand.Exposure(-100f))
        until("明るさが変わらない") { seen.exposureEv == controller.activeCamera()!!.minExposureEv }

        val before = scenes.collection.value
        remote.send(CompanionCommand.SwitchScene("無い場面"))
        remote.send(CompanionCommand.ShowLayer("無いもの", false))
        remote.send(CompanionCommand.Zoom(0f))
        remote.send(CompanionCommand.UnpinComment)
        remote.send(CompanionCommand.CameraOff(true))
        until("カメラが隠れない") { seen.cameraOff && controller.status.value.cameraOff }
        remote.send(CompanionCommand.CameraOff(false))
        until("カメラが戻らない") { !seen.cameraOff }
        remote.send(CompanionCommand.React(ReactionKind.CLAP))
        until("演出が出ない") { app.parts.engine.overlay.reaction?.kind == ReactionKind.CLAP }
        remote.send(CompanionCommand.SwitchScene("wait"))
        until("場面が変わらない") { scenes.collection.value.activeSceneId == "wait" }
        assertEquals(before.scenes, scenes.collection.value.scenes)
        assertEquals(Stage.LIVE, controller.status.value.stage)

        remote.send(CompanionCommand.EndLive)
        until("終わらない") { controller.status.value.stage != Stage.LIVE }
    }
}
