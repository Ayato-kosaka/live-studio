package app.livecaster.live

import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.core.Clock
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Opening
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.ReactionKind
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.Stroke
import app.livecaster.core.scene.TextMotion
import app.livecaster.core.scene.addLayer
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.Secret
import app.livecaster.media.CameraControls
import app.livecaster.media.EngineCapabilities
import app.livecaster.media.EngineFailure
import app.livecaster.media.EngineState
import app.livecaster.media.VideoMode
import app.livecaster.media.WhiteBalance
import app.livecaster.scene.withPip
import app.livecaster.scene.withScene
import app.livecaster.store.BgmChoice
import app.livecaster.store.BgmTrack
import app.livecaster.store.SoundSettings
import app.livecaster.stream.PublishState
import app.livecaster.ui.NewLayers
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Test
import org.junit.runner.RunWith

/** 配信中の映像と音の操作（F-22〜F-29）が、映像の側まで届くこと。 */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
class StageControlsTest {
    private fun TestScope.app(signIn: Boolean = false, remoteJson: String? = null): TestApp {
        val clock = object : Clock {
            override fun monotonicMs() = 1_000_000 + testScheduler.currentTime

            override fun epochMs() = 1_798_000_000_000 + testScheduler.currentTime
        }
        return TestApp(backgroundScope, StandardTestDispatcher(testScheduler), signIn, remoteJson, clock).also {
            it.graph.start()
            runCurrent()
        }
    }

    private val TestApp.controller get() = graph.controller
    private val TestApp.status get() = graph.controller.status.value
    private val TestApp.shown get() = checkNotNull(parts.engine.scene)

    private suspend fun TestScope.live(app: TestApp) {
        app.graph.keys.save(Secret("abcd-efgh-1234"))
        app.controller.openPreview()
        runCurrent()
        app.controller.start(StartRequest.StreamKey)
        runCurrent()
        assertEquals(Stage.LIVE, app.status.stage)
    }

    private suspend fun TestApp.addOpening(durationMs: Long = 30_000) {
        val intro = Scene("intro", "始まり", Orientation.PORTRAIT, layers = listOf(NewLayers.text("まもなく")))
        graph.scenes.update { it.withScene(intro).copy(opening = Opening("intro", durationMs)) }
    }

    @Test
    fun opensWithTheChosenSceneAndMovesOnByItself() = runTest {
        val app = app()
        app.addOpening()
        runCurrent()
        assertEquals("default", app.shown.id, "準備の画面では、使っている場面を見せる")
        live(app)
        assertEquals("intro", app.shown.id)
        assertEquals("default", app.graph.scenes.collection.value.activeSceneId, "保存した場面は変えない")
        advanceTimeBy(29_000)
        assertEquals("intro", app.shown.id)
        advanceTimeBy(1_100)
        assertEquals("default", app.shown.id)
        assertNull(app.status.openingEndsAtMs)
    }

    /** 仕様3-1章：足した機能は、どれも遠隔の設定で止められる。保存した場面と設定は変えない。 */
    @Test
    fun everythingLaidOverTheCameraCanBeStoppedFromAfar() = runTest {
        val stopped = listOf("QR", "DRAWING", "MANUAL_CAMERA", "HIGH_QUALITY", "EXTERNAL_MIC", "PLAYLIST")
        val app = app(remoteJson = """{"version": 1, "disable": [${stopped.joinToString { """{"feature": "$it"}""" }}]}""")
        val quality = QualityTarget(Resolution.P1440, 60, 18_000)
        app.change { it.copy(quality = quality, sound = SoundSettings(microphone = "usb")) }
        val portrait = Orientation.PORTRAIT
        app.graph.scenes.update { all -> all.withScene(listOf(NewLayers.qr("https://example.invalid/", portrait), NewLayers.drawing()).fold(all.active, Scene::addLayer)) }
        app.addOpening()
        live(app)
        app.controller.setDrawing(listOf(Stroke(listOf(0f, 0f, 1f, 1f))))
        app.controller.setIso(400)
        runCurrent()
        assertEquals("default", app.shown.id)
        assertIs<Layer.Camera>(app.shown.layers.single())
        assertFalse(app.status.camera.isManual)
        assertNull(app.status.audio.microphone)
        assertEquals(Resolution.P1080 to 30, checkNotNull(app.parts.engine.config).quality.run { resolution to fps })
        assertEquals(3, app.graph.scenes.collection.value.active.layers.size)
        assertEquals(quality, app.graph.settings.data.first().quality)
    }

    @Test
    fun openingCanBeCutShort() = runTest {
        val app = app()
        app.addOpening()
        live(app)
        app.controller.endOpening()
        runCurrent()
        assertEquals("default", app.shown.id)
        assertNull(app.status.openingEndsAtMs)
    }

    @Test
    fun choosingASceneEndsTheOpening() = runTest {
        val app = app()
        app.addOpening()
        app.graph.scenes.update { it.withScene(Scene("third", "ほか")) }
        live(app)
        app.graph.scenes.update { it.copy(activeSceneId = "third") }
        runCurrent()
        assertEquals("third", app.shown.id)
    }

    @Test
    fun endingDuringTheOpeningLeavesNothingBehind() = runTest {
        val app = app()
        app.addOpening()
        live(app)
        app.controller.setCameraOff(true)
        app.controller.setDrawing(listOf(Stroke(listOf(0f, 0f, 1f, 1f))))
        app.controller.end(completeBroadcast = true)
        runCurrent()
        assertEquals("default", app.shown.id)
        assertIs<Layer.Camera>(app.shown.layers.single())
        assertFalse(app.status.cameraOff)
        assertTrue(app.status.drawing.isEmpty())
    }

    @Test
    fun openingForTheOtherOrientationIsSkipped() = runTest {
        val app = app()
        app.graph.scenes.update {
            it.withScene(Scene("wide", "横", Orientation.LANDSCAPE)).copy(opening = Opening("wide"))
        }
        live(app)
        assertEquals("default", app.shown.id)
        assertNull(app.status.openingEndsAtMs)
    }

    @Test
    fun hidingTheCameraReleasesItAndKeepsTheRest() = runTest {
        val app = app()
        app.graph.scenes.update { all -> all.withScene(all.active.withPip(true).addLayer(NewLayers.clock(Orientation.PORTRAIT))) }
        live(app)
        app.controller.setCameraOff(true)
        runCurrent()
        assertTrue(app.shown.layers.none { it is Layer.Camera || it is Layer.CameraPip })
        assertEquals(STANDBY_TEXT, assertIs<Layer.Text>(app.shown.layers.first()).text)
        assertIs<Layer.Clock>(app.shown.layers.last())

        app.change { it.copy(standbyImageId = "x.png") }
        runCurrent()
        assertEquals("x.png", assertIs<Layer.Image>(app.shown.layers.first()).assetId)

        app.controller.setCameraOff(false)
        runCurrent()
        assertIs<Layer.Camera>(app.shown.layers.first())
    }

    @Test
    fun drawingLiesOnTopAndIsNotSaved() = runTest {
        val app = app()
        live(app)
        val line = Stroke(listOf(0.1f, 0.1f, 0.2f, 0.2f))
        app.controller.setDrawing(listOf(line))
        runCurrent()
        assertEquals(listOf(line), assertIs<Layer.Drawing>(app.shown.layers.last()).strokes)
        assertTrue(app.graph.scenes.collection.value.active.layers.none { it is Layer.Drawing })
        app.controller.setDrawing(emptyList())
        runCurrent()
        assertTrue(app.shown.layers.none { it is Layer.Drawing })
    }

    @Test
    fun reactionsWorkWithoutAnAccount() = runTest {
        val app = app()
        live(app)
        app.controller.react(ReactionKind.CLAP)
        runCurrent()
        val first = assertNotNull(app.parts.engine.overlay.reaction)
        app.controller.react(ReactionKind.CLAP)
        runCurrent()
        val second = assertNotNull(app.parts.engine.overlay.reaction)
        assertEquals(ReactionKind.CLAP, second.kind)
        assertTrue(second.id > first.id, "同じものを続けて押しても、2回目として出す")
    }

    @Test
    fun remoteCanStopMotionButKeepsTheWords() = runTest {
        val app = app(remoteJson = """{"version":1,"disable":[{"feature":"MOTION"}]}""")
        app.graph.scenes.update { it.withScene(it.active.addLayer(NewLayers.text("流れる字").copy(motion = TextMotion.SCROLL))) }
        live(app)
        val text = assertIs<Layer.Text>(app.shown.layers.last())
        assertEquals("流れる字", text.text)
        assertEquals(TextMotion.NONE, text.motion)
        assertFalse(checkNotNull(app.parts.engine.config).animatedImages)
        app.controller.react(ReactionKind.LOVE)
        runCurrent()
        assertNull(app.parts.engine.overlay.reaction)
    }

    @Test
    fun commentsFlowOnlyWhereThereIsAPlaceForThem() = runTest {
        val app = app(signIn = true)
        app.controller.openPreview()
        runCurrent()
        app.controller.start(StartRequest.NewBroadcast("朝の散歩", Privacy.UNLISTED, madeForKids = false))
        runCurrent()
        val chat = app.parts.chat!!
        repeat(20) { chat.receive(ChatEvent.Text("t$it", 1_798_000_000_000 + it, ChatAuthor("c$it", "だれか"), "おはよう $it")) }
        runCurrent()
        assertTrue(app.parts.engine.overlay.comments.isEmpty())

        app.graph.scenes.update { it.withScene(it.active.addLayer(NewLayers.comments(Orientation.PORTRAIT).copy(maxCount = 3))) }
        runCurrent()
        assertEquals(listOf("t17", "t18", "t19"), app.parts.engine.overlay.comments.map { it.id })
        chat.removeLocally("t18")
        runCurrent()
        assertEquals(listOf("t16", "t17", "t19"), app.parts.engine.overlay.comments.map { it.id }, "非表示にしたものは、配信からも消える")
    }

    @Test
    fun soundSettingsReachTheEngine() = runTest {
        val app = app()
        app.change {
            it.copy(
                sound = SoundSettings(mic = 1.5f, alert = 0.5f, playlist = 0.25f, feeds = mapOf(FeedSource.EXTERNAL_CAMERA to 0.75f), microphone = "usb", noiseReduction = true),
                bgm = BgmChoice(listOf(BgmTrack("content://a", "一"), BgmTrack("content://b", "二"))),
            )
        }
        runCurrent()
        val audio = app.parts.engine.audio
        assertEquals(1.5f, audio.micGain)
        assertEquals(0.5f, audio.alertVolume)
        assertEquals(0.25f, audio.playlistVolume)
        assertEquals(0.75f, audio.feedVolume[FeedSource.EXTERNAL_CAMERA])
        assertEquals("usb", audio.microphone)
        assertTrue(audio.noiseReduction)
        assertEquals(listOf("content://a", "content://b"), audio.bgm?.tracks?.map { it.toString() })

        app.change { it.copy(bgm = it.bgm.copy(tracks = emptyList())) }
        runCurrent()
        assertNull(app.parts.engine.audio.bgm)
        assertEquals(1.5f, app.parts.engine.audio.micGain, "ほかの音量は変えない")
    }

    @Test
    fun manualCameraGoesBackToAutomaticAndIsForgottenOnFlip() = runTest {
        val app = app()
        app.parts.engine.capabilities = app.parts.engine.capabilities.let { all -> all.copy(cameras = all.cameras.map { it.copy(hasFocusPoint = it.facing == CameraFacing.BACK) }) }
        app.controller.focusAt(0.25f, 1.2f)
        app.controller.setIso(400)
        app.controller.setShutter(8_000_000)
        app.controller.setWhiteBalance(WhiteBalance.CLOUDY)
        app.controller.setZoom(2f)
        val manual = app.parts.engine.camera
        assertEquals(1f, manual.focus?.y, "画の外を押しても、端に収める")
        assertTrue(manual.isManual)
        app.controller.automaticCamera()
        assertEquals(CameraControls(zoom = 2f), app.parts.engine.camera)

        app.controller.setIso(400)
        app.controller.flipCamera()
        runCurrent()
        assertFalse(app.parts.engine.camera.isManual)
        app.controller.focusAt(0.5f, 0.5f)
        assertNull(app.parts.engine.camera.focus, "合わせられないカメラでは何もしない")
    }

    @Test
    fun hevcIsUsedOnlyWhereThePhoneCan() = runTest {
        val app = app()
        app.change { it.copy(hevc = true, keyFrameIntervalSec = 1, quality = QualityTarget(Resolution.P1080, 30, 6_000)) }
        app.parts.engine.capabilities = app.parts.engine.capabilities.copy(videoModes = EngineCapabilities.BASIC_VIDEO_MODES)
        app.controller.openPreview()
        runCurrent()
        assertEquals(VideoCodec.H264, app.parts.engine.config?.codec)
        assertEquals(1, app.parts.engine.config?.keyFrameIntervalSec)

        app.parts.engine.capabilities = app.parts.engine.capabilities.copy(videoModes = EngineCapabilities.BASIC_VIDEO_MODES + VideoMode(VideoCodec.HEVC, Resolution.P1080, 30))
        app.graph.keys.save(Secret("abcd-efgh-1234"))
        app.controller.start(StartRequest.StreamKey)
        runCurrent()
        assertEquals(VideoCodec.HEVC, app.parts.engine.config?.codec)
        assertNull(app.parts.publisher?.target, "映像の形が決まるまで、つなぎに行かない")
        // 形がいつまでも来なくても、始めるのをやめない。
        advanceTimeBy(5_100)
        assertEquals(Stage.LIVE, app.status.stage)
        assertEquals(1, app.parts.engine.sinks.size)
    }

    /** 遅らせる部品は止めるまで動き続けるので、途中で落ちた試験でも必ず閉じる。 */
    private fun delayedTest(remoteJson: String? = null, body: suspend TestScope.(TestApp) -> Unit) = runTest {
        val app = app(remoteJson = remoteJson)
        app.parts.delayDispatcher = StandardTestDispatcher(testScheduler)
        app.change { it.copy(delaySec = 30) }
        try {
            live(app)
            body(app)
        } finally {
            app.parts.latest?.close()
        }
    }

    /** 映像の側から、1秒に10コマと、2秒ごとのキーフレームを流す。 */
    private fun TestScope.shoot(app: TestApp, seconds: Int) {
        repeat(seconds * 10) {
            val at = testScheduler.currentTime
            val frame = EncodedFrame(EncodedFrame.Kind.VIDEO, ByteArray(100) { 1 }, at * 1_000, isKeyFrame = it % 20 == 0)
            app.parts.engine.sinks.forEach { sink -> sink.onFrame(frame) }
            advanceTimeBy(100)
        }
        runCurrent()
    }

    @Test
    fun delayedStreamCanFinishWhatItHasShot() = delayedTest { app ->
        shoot(app, 40)
        val delay = assertNotNull(app.status.delay)
        assertNull(delay.firstSendAtMs)
        assertTrue(delay.remainingMs in 28_000..31_500, "$delay")

        app.controller.end(completeBroadcast = true, sendRest = true)
        runCurrent()
        assertEquals(Stage.ENDING, app.status.stage)
        assertTrue(app.status.sendingRest)
        assertFalse(app.parts.engine.state.value is EngineState.Running, "撮るのは、先に終える")
        advanceTimeBy(20_000)
        assertEquals(Stage.ENDING, app.status.stage)
        advanceTimeBy(15_000)
        assertEquals(Stage.PREPARING, app.status.stage)
        assertNull(app.status.delay)
        assertFalse(app.status.sendingRest)
    }

    @Test
    fun remainingPartCanBeSkipped() = delayedTest { app ->
        shoot(app, 35)
        app.controller.end(completeBroadcast = true, sendRest = true)
        runCurrent()
        app.controller.skipRest()
        runCurrent()
        advanceTimeBy(100)
        assertEquals(Stage.PREPARING, app.status.stage)
        assertNotNull(app.status.finishedRecapId)
    }

    @Test
    fun delayedStreamGoesOnWhenTheEngineIsRebuilt() = delayedTest { app ->
        shoot(app, 35)
        val target = app.parts.publisher?.target
        app.parts.engine.state.value = EngineState.Failed(EngineFailure.CAMERA)
        advanceTimeBy(1_000)
        assertIs<EngineState.Running>(app.parts.engine.state.value)
        assertIs<PublishState.Live>(app.status.publish)
        assertTrue(app.status.delay!!.remainingMs > 25_000, "溜めた分を捨てない")
        assertEquals(target, app.parts.publisher?.target)
    }

    @Test
    fun withoutDelayNothingIsKept() = delayedTest("""{"version":1,"disable":[{"feature":"STREAM_DELAY"}]}""") { app ->
        assertNull(app.status.delay, "遠隔で止められる")
    }

    @Test
    fun qualityIsLimitedToWhatFitsInMemory() {
        val config = QualityConfig(QualityTarget(Resolution.P1440, 60, 1_000_000))
        val limited = StreamDelay.limit(config, 60_000)
        assertEquals(StreamDelay.maxVideoKbps(60_000), limited.target.videoBitrateKbps)
        assertEquals(limited.target.videoBitrateKbps, limited.startBitrateKbps)
        assertEquals(config, StreamDelay.limit(config, 0))
    }
}
