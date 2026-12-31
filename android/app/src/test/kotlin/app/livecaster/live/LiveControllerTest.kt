package app.livecaster.live

import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.core.Clock
import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatConnection
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalStatus
import app.livecaster.core.metrics.MarkKind
import app.livecaster.core.profile.StartSuggestion
import app.livecaster.core.profile.SuggestionReason
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.addLayer
import app.livecaster.core.youtube.AuthState
import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.BroadcastStatus
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.Secret
import app.livecaster.data.HistoryStore
import app.livecaster.media.EngineFailure
import app.livecaster.media.EngineProblems
import app.livecaster.media.EngineState
import app.livecaster.media.RecordingFailure
import app.livecaster.media.RecordingState
import app.livecaster.scene.camera
import app.livecaster.scene.withPip
import app.livecaster.scene.withScene
import app.livecaster.stream.PublishFailure
import app.livecaster.stream.PublishState
import app.livecaster.ui.NewLayers
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Test
import org.junit.runner.RunWith

/** 配信の進行。部品は仮のもので、つなぎ方と順番だけを見る。 */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
class LiveControllerTest {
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

    private suspend fun TestScope.liveWithKey(app: TestApp) {
        app.graph.keys.save(Secret("abcd-efgh-1234"))
        app.controller.openPreview()
        runCurrent()
        app.controller.start(StartRequest.StreamKey)
        runCurrent()
    }

    private fun TestScope.liveWithAccount(app: TestApp) {
        app.controller.openPreview()
        runCurrent()
        app.controller.start(StartRequest.NewBroadcast("朝の散歩", Privacy.UNLISTED, madeForKids = false))
        runCurrent()
    }

    @Test
    fun startsAndEndsWithOnlyAStreamKey() = runTest {
        val app = app()
        liveWithKey(app)
        assertEquals(Stage.LIVE, app.status.stage)
        assertEquals("abcd-efgh-1234", app.parts.publisher?.target?.streamKey?.value)
        assertTrue(app.foreground.running)
        assertEquals(1, app.parts.engine.sinks.size)
        assertIs<EngineState.Running>(app.parts.engine.state.value)

        advanceTimeBy(10_500)
        app.controller.end(completeBroadcast = true)
        runCurrent()
        assertEquals(Stage.PREPARING, app.status.stage)
        assertFalse(app.foreground.running)
        assertEquals(EngineState.Idle, app.parts.engine.state.value)
        val recap = app.graph.history.recaps.value.single()
        assertEquals(recap.id, app.status.finishedRecapId)
        assertEquals(6_100, recap.summary.averageKbps)
        assertNull(app.controller.interrupted())
        assertEquals(1, app.parts.profileStore.profile.outcomes.size)
    }

    @Test
    fun 終える途中で部品が失敗しても_カメラを放して準備に戻り_記録は残る() = runTest {
        val app = app()
        liveWithKey(app)
        advanceTimeBy(10_500)
        app.parts.engine.breaksOnStop = true
        app.controller.end(completeBroadcast = true)
        runCurrent()
        assertEquals(Stage.PREPARING, app.status.stage)
        assertFalse(app.foreground.running)
        assertEquals(EngineState.Idle, app.parts.engine.state.value)
        assertTrue(app.parts.engine.sinks.isEmpty())
        assertNotNull(app.controller.interrupted())

        liveWithKey(app)
        assertEquals(Stage.LIVE, app.status.stage)
    }

    @Test
    fun missingKeyReturnsToPreparing() = runTest {
        val app = app()
        app.controller.openPreview()
        app.controller.start(StartRequest.StreamKey)
        runCurrent()
        assertEquals(Stage.PREPARING, app.status.stage)
        assertEquals(StartFailure.NO_STREAM_KEY, app.status.startFailure)
        assertFalse(app.foreground.running)
        assertEquals(EngineState.Ready, app.parts.engine.state.value)
    }

    @Test
    fun rejectedKeyIsReportedAndEverythingIsReleased() = runTest {
        val app = app()
        app.parts.nextPublishFailure = PublishFailure.REJECTED
        liveWithKey(app)
        assertEquals(StartFailure.REJECTED, app.status.startFailure)
        assertTrue(app.parts.engine.sinks.isEmpty())
        assertTrue(app.graph.history.recaps.value.isEmpty())
        assertTrue(app.parts.sessionLogs.logs.isEmpty())
        assertNull(app.controller.interrupted())
    }

    @Test
    fun refusedForegroundServiceDoesNotStart() = runTest {
        val app = app()
        app.foreground.allowed = false
        liveWithKey(app)
        assertEquals(StartFailure.BACKGROUND, app.status.startFailure)
        assertNull(app.parts.publisher)
    }

    @Test
    fun keepsTheSameBroadcastAcrossALostConnection() = runTest {
        val app = app(signIn = true)
        liveWithAccount(app)
        val api = assertNotNull(app.api)
        val publisher = assertNotNull(app.parts.publisher)
        assertEquals(BroadcastStatus.LIVE, api.broadcasts.values.single().status)

        publisher.lose()
        advanceTimeBy(15 * 60_000)
        assertEquals(Stage.LIVE, app.status.stage)
        assertEquals(BroadcastStatus.LIVE, api.broadcasts.values.single().status)
        publisher.connected(reconnects = 1)
        runCurrent()
        val marks = app.parts.sessionLogs.logs.values.single().marks.map { it.kind }
        assertEquals(1, marks.count { it == MarkKind.DISCONNECTED })
        assertEquals(1, marks.count { it == MarkKind.RECONNECTED })
        assertTrue(publisher === app.parts.publisher)
    }

    @Test
    fun networkChangeWakesThePublisher() = runTest {
        val app = app()
        liveWithKey(app)
        app.device.networkChanges.tryEmit(Unit)
        runCurrent()
        assertEquals(1, app.parts.publisher?.networkChanges)
    }

    @Test
    fun restartsSendingAfterThePublisherGivesUp() = runTest {
        val app = app()
        liveWithKey(app)
        app.parts.publisher!!.state.value = PublishState.Failed(PublishFailure.REJECTED)
        advanceTimeBy(5_000)
        assertIs<PublishState.Live>(app.parts.publisher!!.state.value)
        assertEquals(Stage.LIVE, app.status.stage)
    }

    @Test
    fun rebuildsTheEngineWhenItFailsWhileLive() = runTest {
        val app = app()
        liveWithKey(app)
        app.parts.engine.nextPrepareFailure = EngineFailure.CAMERA
        app.parts.engine.state.value = EngineState.Failed(EngineFailure.CAMERA)
        advanceTimeBy(10_000)
        assertIs<EngineState.Running>(app.parts.engine.state.value)
        assertIs<PublishState.Live>(app.parts.publisher!!.state.value)
        assertEquals(Stage.LIVE, app.status.stage)
    }

    @Test
    fun keepsRestartingWhileTheServerKeepsRefusing() = runTest {
        val app = app()
        liveWithKey(app)
        val publisher = app.parts.publisher!!
        // 始め直しても、すぐ同じ理由で断られる。値が変わらないので、状態の知らせは届かない。
        publisher.refusals = 5
        publisher.state.value = PublishState.Failed(PublishFailure.REJECTED)
        advanceTimeBy(60_000)
        assertIs<PublishState.Live>(publisher.state.value)
        assertEquals(Stage.LIVE, app.status.stage)
    }

    @Test
    fun 断られ続けたら間を延ばし_回線が替わればすぐ送り直す() = runTest {
        val app = app()
        liveWithKey(app)
        val publisher = app.parts.publisher!!
        publisher.refusals = 1_000
        publisher.state.value = PublishState.Failed(PublishFailure.REJECTED)
        advanceTimeBy(10 * 60_000)
        // 3秒ごとのままだと200回になる。
        assertTrue(1_000 - publisher.refusals in 55..65, "${1_000 - publisher.refusals}回")

        publisher.refusals = 0
        app.device.networkChanges.tryEmit(Unit)
        runCurrent()
        assertIs<PublishState.Live>(publisher.state.value)
    }

    @Test
    fun 端末の値を1つ読めなくても_1秒ごとの仕事は続く() = runTest {
        val app = app()
        liveWithKey(app)
        app.device.brokenLoad = true
        advanceTimeBy(20_000)
        app.device.brokenLoad = false
        val log = app.parts.sessionLogs.logs.values.single()
        val before = log.samples.size
        advanceTimeBy(10_500)
        assertTrue(log.samples.size >= before + 9, "${log.samples.size - before}件")
    }

    @Test
    fun publisherAndEngineFailingTogetherRecover() = runTest {
        val app = app()
        liveWithKey(app)
        app.parts.publisher!!.state.value = PublishState.Failed(PublishFailure.NETWORK)
        advanceTimeBy(2_000)
        app.parts.engine.state.value = EngineState.Failed(EngineFailure.GPU)
        advanceTimeBy(20_000)
        assertIs<EngineState.Running>(app.parts.engine.state.value)
        assertIs<PublishState.Live>(app.parts.publisher!!.state.value)
    }

    @Test
    fun keepsRebuildingWhenTheEngineFailsAgainAtOnce() = runTest {
        val app = app()
        liveWithKey(app)
        app.parts.engine.failuresAfterStart = 4
        app.parts.engine.state.value = EngineState.Failed(EngineFailure.GPU)
        advanceTimeBy(120_000)
        assertIs<EngineState.Running>(app.parts.engine.state.value)
        assertIs<PublishState.Live>(app.parts.publisher!!.state.value)
        assertEquals(Stage.LIVE, app.status.stage)
    }

    @Test
    fun 作り直しの途中で部品が思わぬ失敗をしても_作り直しを続ける() = runTest {
        val app = app()
        liveWithKey(app)
        app.parts.engine.breaksOnStart = 2
        app.parts.engine.state.value = EngineState.Failed(EngineFailure.GPU)
        advanceTimeBy(60_000)
        assertIs<EngineState.Running>(app.parts.engine.state.value)
        assertIs<PublishState.Live>(app.parts.publisher!!.state.value)
    }

    @Test
    fun recordingGoesOnAfterTheEngineIsRebuiltUnlessTheUserStoppedIt() = runTest {
        val app = app()
        liveWithKey(app)
        app.controller.toggleRecording()
        runCurrent()
        fun breakEngine() {
            // 作り直しでは、録っていた分は閉じられる。
            app.parts.engine.recording.value = RecordingState.Finished(emptyList())
            app.parts.engine.state.value = EngineState.Failed(EngineFailure.GPU)
        }
        breakEngine()
        advanceTimeBy(20_000)
        assertIs<RecordingState.On>(app.parts.engine.recording.value)

        app.controller.toggleRecording()
        runCurrent()
        breakEngine()
        advanceTimeBy(20_000)
        assertIs<RecordingState.Finished>(app.parts.engine.recording.value)
    }

    @Test
    fun cameraLostWhileAskingYouTubeIsReported() = runTest {
        val app = app(signIn = true)
        app.api!!.beforeCreate = { app.parts.engine.state.value = EngineState.Failed(EngineFailure.CAMERA) }
        liveWithAccount(app)
        assertEquals(StartFailure.CAMERA, app.status.startFailure)
        assertEquals(Stage.PREPARING, app.status.stage)
        assertFalse(app.foreground.running)
        assertEquals(EngineState.Ready, app.parts.engine.state.value)
    }

    @Test
    fun cameraLostWhileConnectingIsReported() = runTest {
        val app = app()
        app.parts.neverConnect = true
        liveWithKey(app)
        assertEquals(Stage.STARTING, app.status.stage)
        app.parts.engine.state.value = EngineState.Failed(EngineFailure.GPU)
        runCurrent()
        assertEquals(StartFailure.ENCODER, app.status.startFailure)
    }

    @Test
    fun unexpectedFailureWhileStartingIsReportedNotThrown() = runTest {
        val app = app(signIn = true)
        app.api!!.beforeCreate = { throw IllegalStateException("思わぬ失敗") }
        liveWithAccount(app)
        assertEquals(StartFailure.OTHER, app.status.startFailure)
        assertFalse(app.foreground.running)
    }

    @Test
    fun endsNormallyWhenTheProfileCannotBeSaved() = runTest {
        val app = app()
        liveWithKey(app)
        app.parts.profileStore.full = true
        advanceTimeBy(5_000)
        app.controller.end(completeBroadcast = true)
        runCurrent()
        assertEquals(Stage.PREPARING, app.status.stage)
        assertFalse(app.foreground.running)
        assertEquals(1, app.graph.history.recaps.value.size)
    }

    @Test
    fun cancellingTheStartLeavesNothingRunning() = runTest {
        val app = app()
        app.graph.keys.save(Secret("abcd-efgh-1234"))
        app.controller.openPreview()
        runCurrent()
        app.parts.neverConnect = true
        app.controller.start(StartRequest.StreamKey)
        runCurrent()
        assertEquals(Stage.STARTING, app.status.stage)
        app.controller.cancelStart()
        runCurrent()
        assertEquals(Stage.PREPARING, app.status.stage)
        assertNull(app.status.startFailure)
        assertFalse(app.foreground.running)
        assertEquals(EngineState.Ready, app.parts.engine.state.value)
    }

    /** 映りを開く途中で「始める」を押し、すぐやめる。順番を待っているだけなので、始める手順は1行も動いていない。 */
    @Test
    fun cancellingBeforeTheStartGetsItsTurnGoesBackToPreparing() = runTest {
        val app = app()
        app.graph.keys.save(Secret("abcd-efgh-1234"))
        val opened = CompletableDeferred<Unit>()
        app.parts.engine.whilePreparing = opened::await
        app.controller.openPreview()
        runCurrent()
        app.controller.start(StartRequest.StreamKey)
        runCurrent()
        assertEquals(Stage.STARTING, app.status.stage)
        app.controller.cancelStart()
        runCurrent()
        assertEquals(Stage.PREPARING, app.status.stage)
        opened.complete(Unit)
        runCurrent()
        assertEquals(EngineState.Ready, app.parts.engine.state.value)
        app.controller.start(StartRequest.StreamKey)
        runCurrent()
        assertEquals(Stage.LIVE, app.status.stage)
    }

    /** 何が動いていて熱くなったかを、記録から引けるようにする。 */
    @Test
    fun recordsWhatWasSwitchedOnAndWhichSettingsWereInForce() = runTest {
        val app = app(remoteJson = """{"version": 1, "revision": "r7", "disable": [{"feature": "NO_SUCH"}]}""")
        liveWithKey(app)
        app.change { it.copy(effects = EffectSettings(smoothing = 0.5f)) }
        app.graph.scenes.update { it.withScene(it.active.addLayer(Layer.Widget("w", Frame(0f, 0f, 0.5f, 0.5f), url = "https://example.invalid/"))) }
        app.controller.setExposure(1f)
        app.controller.toggleRecording()
        advanceTimeBy(2_000)
        app.controller.setExposure(0f)
        app.parts.engine.problems.value = EngineProblems(setOf(EngineFailure.MICROPHONE))
        advanceTimeBy(2_000)
        val log = app.parts.sessionLogs.logs.values.single()
        assertEquals("r7", log.header.remoteRevision)
        fun marked(kind: MarkKind) = log.marks.filter { it.kind == kind }.map { it.detail }
        assertEquals(setOf("BEAUTY", "WIDGET", "MANUAL_CAMERA", "RECORDING"), marked(MarkKind.FEATURE_ON).toSet())
        assertEquals(4, marked(MarkKind.FEATURE_ON).size, "変わったときだけ書く")
        assertEquals(listOf("MANUAL_CAMERA"), marked(MarkKind.FEATURE_OFF))
        assertEquals(listOf("MICROPHONE"), marked(MarkKind.ERROR).filterNot { it.startsWith("remote:") })
        assertEquals(1, marked(MarkKind.ERROR).count { it.startsWith("remote:") })
    }

    @Test
    fun youTubeNumbersAreForgottenInTheRecordsToo() = runTest {
        val app = app(signIn = true)
        val now = app.parts.clock.epochMs()
        assertEquals(now - HistoryStore.KEEP_YOUTUBE_MS, app.parts.sessionLogs.forgottenBeforeEpochMs, "アプリを開いたとき")
        liveWithAccount(app)
        app.controller.forgetAccount()
        assertEquals(app.parts.sessionLogs.logs.values.single().header.startedAtEpochMs, app.parts.sessionLogs.forgottenBeforeEpochMs, "書いている途中の回には触らない")
        app.controller.end(completeBroadcast = true)
        runCurrent()
        assertEquals(Long.MAX_VALUE, app.parts.sessionLogs.forgottenBeforeEpochMs)
        val recap = app.graph.history.recaps.value.single()
        assertNull(recap.insights)
        assertNull(recap.watchUrl)
        assertEquals("朝の散歩", recap.title, "利用者がこのアプリで入れた題は残る")
    }

    @Test
    fun stoppingOnThisPhoneKeepsTheBroadcastForAnother() = runTest {
        val app = app(signIn = true)
        liveWithAccount(app)
        app.controller.end(completeBroadcast = false)
        runCurrent()
        assertEquals(BroadcastStatus.LIVE, app.api!!.broadcasts.values.single().status)
        assertNull(app.graph.history.recaps.value.single().leftOpenBroadcastId)
    }

    @Test
    fun continuesABroadcastWithItsOwnStream() = runTest {
        val app = app(signIn = true)
        app.api!!.put(Broadcast("other", "旅の続き", Privacy.PUBLIC, BroadcastStatus.LIVE, boundStreamId = "stream-9", liveChatId = "chat-9", autoStop = true))
        app.controller.openPreview()
        app.controller.start(StartRequest.Continue("other"))
        runCurrent()
        assertEquals(Stage.LIVE, app.status.stage)
        assertEquals("stream-9", app.api.broadcasts.getValue("other").boundStreamId)
        assertFalse(app.api.broadcasts.getValue("other").autoStop, "圏外になっただけで配信が終わらないように")
        assertEquals(ChatConnection.LIVE, app.parts.chat!!.state.value.connection)
    }

    @Test
    fun refusesToContinueAFinishedBroadcast() = runTest {
        val app = app(signIn = true)
        app.api!!.put(Broadcast("done", "終わった配信", Privacy.PUBLIC, BroadcastStatus.COMPLETE))
        app.controller.openPreview()
        app.controller.start(StartRequest.Continue("done"))
        runCurrent()
        assertEquals(StartFailure.BROADCAST_ENDED, app.status.startFailure)
    }

    @Test
    fun remembersABroadcastItCouldNotClose() = runTest {
        val app = app(signIn = true)
        liveWithAccount(app)
        app.api!!.nextError = LiveApiError.FORBIDDEN
        app.controller.end(completeBroadcast = true)
        runCurrent()
        val recap = app.graph.history.recaps.value.single()
        assertEquals("broadcast-1", recap.leftOpenBroadcastId)
        assertTrue(app.controller.completeLeftOpen(recap))
        assertEquals(BroadcastStatus.COMPLETE, app.api.broadcasts.values.single().status)
        assertNull(app.graph.history.recaps.value.single().leftOpenBroadcastId)
    }

    @Test
    fun mutesDuringACallAndRestoresAfterwards() = runTest {
        val app = app()
        liveWithKey(app)
        app.device.state.value = app.device.state.value.copy(inCall = true)
        runCurrent()
        assertTrue(app.parts.engine.audio.micMuted)
        assertFalse(app.status.micMuted)
        app.device.state.value = app.device.state.value.copy(inCall = false)
        runCurrent()
        assertFalse(app.parts.engine.audio.micMuted)
    }

    @Test
    fun ownMuteSurvivesACall() = runTest {
        val app = app()
        liveWithKey(app)
        app.controller.toggleMute()
        app.device.state.value = app.device.state.value.copy(inCall = true)
        runCurrent()
        app.device.state.value = app.device.state.value.copy(inCall = false)
        runCurrent()
        assertTrue(app.parts.engine.audio.micMuted)
    }

    @Test
    fun flippingTheCameraChangesTheSceneAndResetsZoom() = runTest {
        val app = app()
        liveWithKey(app)
        app.controller.setZoom(4f)
        app.controller.setTorch(true)
        app.controller.flipCamera()
        runCurrent()
        assertEquals(CameraFacing.FRONT, app.parts.engine.scene?.camera?.facing)
        assertEquals(1f, app.parts.engine.camera.zoom)
        assertFalse(app.parts.engine.camera.torch)
    }

    @Test
    fun recordingFailureDoesNotStopTheStream() = runTest {
        val app = app()
        app.change { it.copy(autoRecord = true) }
        liveWithKey(app)
        assertIs<RecordingState.On>(app.status.recording)
        app.parts.engine.recording.value = RecordingState.Finished(emptyList(), RecordingFailure.NO_SPACE)
        runCurrent()
        assertEquals(Stage.LIVE, app.status.stage)
        assertIs<PublishState.Live>(app.status.publish)
        app.controller.end(true)
        runCurrent()
        assertTrue(app.graph.history.recaps.value.single().recordingInterrupted)
    }

    @Test
    fun switchedOffFeaturesDisappearFromTheVideo() = runTest {
        val app = app(remoteJson = """{"version":1,"disable":[{"feature":"WIDGET"},{"feature":"DUAL_CAMERA"},{"feature":"SOMETHING_NEW"}]}""")
        app.graph.scenes.update {
            it.withScene(it.active.withPip(true).addLayer(NewLayers.widget("https://example.com/w", Orientation.PORTRAIT)))
        }
        runCurrent()
        assertEquals(listOf("camera"), app.parts.engine.scene?.layers?.map { it.id })
        // 保存した場面には残っている。
        assertEquals(3, app.graph.scenes.collection.value.active.layers.size)
    }

    @Test
    fun usesTheSuggestedQualityUntilTheUserDeclines() = runTest {
        val app = app()
        val lower = QualityTarget(Resolution.P720, 30, 4_000)
        app.parts.personalizer.suggestion = StartSuggestion(QualityConfig(lower), reasons = setOf(SuggestionReason.HEAT_HISTORY))
        app.controller.openPreview()
        runCurrent()
        assertEquals(Resolution.P720, app.parts.engine.quality?.resolution)
        app.controller.useOwnSettings()
        runCurrent()
        assertEquals(Resolution.P1080, app.parts.engine.quality?.resolution)
    }

    /** 補正なしで3回、補正ありで1回配信したあとの提案は「補正なし」と「前によく使った場面」になる。それで上書きしない。 */
    @Test
    fun よく使う設定の提案があっても_最後に使った補正と場面のまま開く() = runTest {
        val app = app()
        val chosen = EffectSettings(smoothing = 0.6f)
        app.change { it.copy(effects = chosen) }
        app.graph.scenes.update { it.withScene(Scene("old", "前の場面", Orientation.PORTRAIT)) }
        app.parts.personalizer.suggestion =
            StartSuggestion(QualityConfig(), sceneId = "old", effects = EffectSettings(), reasons = setOf(SuggestionReason.USAGE))
        app.controller.openPreview()
        runCurrent()
        assertEquals(chosen, app.graph.settings.data.first().effects)
        assertEquals(chosen, app.parts.engine.effects)
        assertEquals("default", app.graph.scenes.collection.value.activeSceneId)
    }

    /** 0.6倍のまま次の準備に戻ると、小窓が写真のままになる。 */
    @Test
    fun 配信を終えたら倍率を1倍に戻す() = runTest {
        val app = app()
        liveWithKey(app)
        app.controller.setZoom(0.5f)
        runCurrent()
        app.controller.end(completeBroadcast = true)
        runCurrent()
        assertEquals(1f, app.status.camera.zoom)
        assertEquals(1f, app.parts.engine.camera.zoom)
    }

    @Test
    fun コメントのやり直しが30秒続いたら知らせ_読めたら消す() = runTest {
        val app = app(signIn = true)
        liveWithAccount(app)
        val chat = checkNotNull(app.parts.chat)
        chat.state.value = chat.state.value.copy(connection = ChatConnection.RETRYING)
        advanceTimeBy(29_000)
        assertFalse(app.status.chatStalled)
        advanceTimeBy(2_000)
        assertTrue(app.status.chatStalled)
        chat.state.value = chat.state.value.copy(connection = ChatConnection.LIVE)
        runCurrent()
        assertFalse(app.status.chatStalled)
        chat.state.value = chat.state.value.copy(connection = ChatConnection.RETRYING)
        advanceTimeBy(31_000)
        assertTrue(app.status.chatStalled)
        app.controller.end(completeBroadcast = true)
        runCurrent()
        assertFalse(app.status.chatStalled)
    }

    /** 顔を探すモデルが動かないことを、配信の記録に残す。 */
    @Test
    fun 顔の補正を動かせなければ記録に残す() = runTest {
        val app = app()
        liveWithKey(app)
        app.parts.engine.problems.value = EngineProblems(setOf(EngineFailure.FACE))
        advanceTimeBy(2_100)
        assertTrue(EngineFailure.FACE in app.status.problems)
        val marks = app.parts.sessionLogs.logs.values.single().marks
        assertEquals(1, marks.count { it.kind == MarkKind.ERROR && it.detail == "FACE" })
    }

    @Test
    fun releasesTheCameraInTheBackgroundOnlyWhenNotLive() = runTest {
        val app = app()
        app.controller.openPreview()
        runCurrent()
        app.controller.closePreview()
        runCurrent()
        assertEquals(EngineState.Idle, app.parts.engine.state.value)
        liveWithKey(app)
        app.controller.closePreview()
        runCurrent()
        assertIs<EngineState.Running>(app.parts.engine.state.value)
    }

    @Test
    fun offersToContinueAfterACrash() = runTest {
        val first = app(signIn = true)
        liveWithAccount(first)
        advanceTimeBy(3_500)
        // 終える処理を通らずにプロセスが消えた。同じ置き場所で、もう一度立ち上げる。
        val second = TestApp(
            backgroundScope, StandardTestDispatcher(testScheduler), signIn = true, clock = first.clock,
            directory = first.leftBehind(),
        )
        second.parts.sessionLogs.logs.putAll(first.parts.sessionLogs.logs)
        second.graph.recordingDirectory.mkdirs()
        listOf("recording-1.mp4", "recording-2.mp4.part").forEach { java.io.File(second.graph.recordingDirectory, it).writeText("x") }
        val interrupted = assertNotNull(second.controller.interrupted())
        assertEquals("broadcast-1", interrupted.broadcastId)
        assertEquals("朝の散歩", interrupted.title)
        second.controller.keepInterrupted(interrupted)
        assertNull(second.controller.interrupted())
        val recap = second.graph.history.recaps.value.single()
        assertEquals("朝の散歩", recap.title)
        // 書きかけは再生できないので、見せない。
        assertEquals(listOf("recording-1.mp4"), recap.recordings.map { java.io.File(it).name })
    }

    /** 落ちて続けたとき、一覧と合計が戻り、同じ通知は二度鳴らず、鳴らしていなかった分は鳴る（仕様 F-11）。 */
    @Test
    fun supportComesBackAfterACrashWithoutRingingTwice() = runTest {
        val first = app(signIn = true)
        first.graph.scenes.update { it.withScene(it.active.addLayer(NewLayers.alert(Orientation.PORTRAIT))) }
        liveWithAccount(first)
        first.parts.chat!!.receive(superChat("1"), superChat("2"))
        runCurrent()
        assertEquals("1", first.parts.engine.overlay.alert?.id)
        advanceTimeBy(1_500)

        val second = TestApp(backgroundScope, StandardTestDispatcher(testScheduler), signIn = true, clock = first.clock, directory = first.leftBehind())
        second.api!!.broadcasts.putAll(first.api!!.broadcasts)
        second.graph.start()
        second.graph.scenes.update { it.withScene(it.active.addLayer(NewLayers.alert(Orientation.PORTRAIT))) }
        runCurrent()
        val interrupted = assertNotNull(second.controller.interrupted())
        second.controller.keepInterrupted(interrupted)
        second.controller.start(StartRequest.Continue(assertNotNull(interrupted.broadcastId)))
        runCurrent()
        val chat = second.parts.chat!!
        assertEquals(listOf("1", "2"), chat.earlier.events.map { it.id })
        assertEquals(2, second.controller.supportTotals.value?.money?.single()?.count)
        assertEquals("2", second.parts.engine.overlay.alert?.id, "落ちる前に鳴らし始めた1は、もう鳴らさない")
        chat.receive(superChat("3"))
        advanceTimeBy(8_500)
        assertEquals("3", second.parts.engine.overlay.alert?.id)
        assertEquals(3, second.controller.supportTotals.value?.money?.single()?.count)

        // 落ちた回と続きの回のまとめには、それぞれが受け取った分だけが入る。
        second.controller.end(completeBroadcast = true)
        runCurrent()
        assertEquals(listOf(1, 2), second.graph.history.recaps.value.map { it.insights?.money?.single()?.count })
    }

    /** ログアウトの途中で落ちても、次に開いたときに消し終える。 */
    @Test
    fun dataOfASignedOutAccountIsErasedAtTheNextStart() = runTest {
        val first = app(signIn = true)
        liveWithAccount(first)
        first.controller.end(completeBroadcast = true)
        runCurrent()
        assertNotNull(first.graph.history.recaps.value.single().watchUrl)
        val second = TestApp(backgroundScope, StandardTestDispatcher(testScheduler), signIn = true, clock = first.clock, directory = first.leftBehind())
        second.auth!!.state.value = AuthState.SIGNED_OUT
        second.graph.start()
        runCurrent()
        assertNull(second.graph.history.recaps.value.single().watchUrl)
        assertFalse(second.graph.history.hasAccountData())
    }

    @Test
    fun signingOutWhileStartingLeavesNothingFromYouTube() = runTest {
        val app = app(signIn = true)
        app.parts.neverConnect = true
        app.controller.openPreview()
        app.controller.start(StartRequest.NewBroadcast("朝の散歩", Privacy.PUBLIC, madeForKids = false))
        runCurrent()
        assertEquals(Stage.STARTING, app.status.stage)
        app.controller.forgetAccount()
        app.parts.publisher!!.connected()
        runCurrent()
        assertEquals(Stage.LIVE, app.status.stage)
        advanceTimeBy(5_000)
        assertFalse(app.graph.history.hasAccountData())
        app.controller.end(completeBroadcast = true)
        runCurrent()
        assertNull(app.graph.history.recaps.value.single().watchUrl)
    }

    /** 計測の記録は、書いている途中は消せない。ログアウトのあとに落ちたら、次に開いたときに消す。 */
    @Test
    fun aCrashAfterSigningOutErasesTheNumbersOfThatSessionLater() = runTest {
        val first = app(signIn = true)
        liveWithAccount(first)
        first.controller.forgetAccount()
        advanceTimeBy(2_000)
        val id = first.parts.sessionLogs.logs.keys.single()
        val second = TestApp(backgroundScope, StandardTestDispatcher(testScheduler), signIn = true, clock = first.clock, directory = first.leftBehind())
        second.graph.start()
        runCurrent()
        assertNull(second.controller.interrupted())
        assertEquals(listOf(id), second.parts.sessionLogs.forgotten)
    }

    /** 前の版は、外部カメラの合言葉を設定のファイルに平文で書いていた。 */
    @Test
    fun theOldCameraKeyIsMovedIntoTheSecrets() = runTest {
        val directory = java.nio.file.Files.createTempDirectory("old").toFile()
        val settings = java.io.File(directory, "settings.json").apply { writeText("""{"externalCamera": true, "externalCameraKey": "K7PMX4RT"}""") }
        val app = TestApp(backgroundScope, StandardTestDispatcher(testScheduler), directory = directory)
        app.graph.start()
        runCurrent()
        assertEquals("K7PMX4RT", app.data.secrets.externalCameraKey.value)
        assertTrue(app.graph.settings.data.first().externalCamera)
        directory.walk().filter { it.isFile }.forEach { assertFalse("K7PMX4RT" in it.readText(Charsets.ISO_8859_1), it.name) }
        assertTrue(settings.exists())
    }

    @Test
    fun showsSupportOneByOneOnTheVideo() = runTest {
        val app = app(signIn = true)
        app.graph.scenes.update { it.withScene(it.active.addLayer(NewLayers.alert(Orientation.PORTRAIT))) }
        liveWithAccount(app)
        app.parts.chat!!.receive(superChat("old", agoMs = 60_000), superChat("1"), superChat("2"))
        runCurrent()
        assertEquals("1", app.parts.engine.overlay.alert?.id)
        advanceTimeBy(8_500)
        assertEquals("2", app.parts.engine.overlay.alert?.id)
        advanceTimeBy(8_500)
        assertNull(app.parts.engine.overlay.alert)
    }

    @Test
    fun alertLayerIsRequiredToShowSupport() = runTest {
        val app = app(signIn = true)
        liveWithAccount(app)
        app.parts.chat!!.receive(superChat("1"))
        runCurrent()
        assertNull(app.parts.engine.overlay.alert)
        assertTrue(app.graph.scenes.collection.value.active.layers.none { it is Layer.Alert })
    }

    @Test
    fun startsAlreadyLoweredWhenThePhoneIsHot() = runTest {
        val app = app()
        app.device.state.value = app.device.state.value.copy(batteryC = 46f, thermal = ThermalStatus.CRITICAL)
        app.controller.openPreview()
        runCurrent()
        val lowered = assertNotNull(app.parts.engine.config).quality
        assertEquals(Resolution.P480, lowered.resolution)
        assertEquals(PreviewMode.FULL, lowered.preview, "準備の画面では映りを見せる")

        liveWithKey(app)
        assertEquals(Resolution.P480, app.parts.engine.quality?.resolution)
        assertEquals(PreviewMode.OFF, app.parts.engine.quality?.preview)
        advanceTimeBy(2_000)
        val marks = app.parts.sessionLogs.logs.values.single().marks.map { it.kind }
        assertFalse(MarkKind.QUALITY_CHANGED in marks, "始めた直後に画質を変えない")
        assertEquals(Stage.LIVE, app.status.stage)
    }

    @Test
    fun picksOutSpamButNeverRemovesItByItself() = runTest {
        val app = app(signIn = true)
        liveWithAccount(app)
        repeat(4) { app.parts.chat!!.receive(ChatEvent.Text("t$it", 1_798_000_000_000 + it, ChatAuthor("c", "だれか"), "登録して")) }
        runCurrent()
        val suspect = app.controller.suspects.value.single()
        assertEquals("t3", suspect.event.id)
        assertEquals(4, app.parts.chat!!.display.value.events.size)
        assertTrue(app.api!!.deleted.isEmpty())

        app.controller.notSpam(suspect.event)
        assertTrue(app.controller.suspects.value.isEmpty())
        app.parts.chat.receive(ChatEvent.Text("t4", 1_798_000_000_005, ChatAuthor("c", "だれか"), "登録して"))
        runCurrent()
        assertEquals(1, app.controller.suspects.value.size)
        // YouTube で追放された人のものは、もう並べない。
        app.parts.chat.receive(ChatEvent.UserBanned("b", 1_798_000_000_006, "c"))
        runCurrent()
        assertTrue(app.controller.suspects.value.isEmpty())
    }

    private fun superChat(id: String, agoMs: Long = 0) = ChatEvent.SuperChat(id, 1_798_000_000_000 - agoMs, ChatAuthor("c$id", "視聴者$id"), ChatAmount(500_000_000, "JPY", "￥500"), tier = 2)


}
