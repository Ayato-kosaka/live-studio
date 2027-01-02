package app.livecaster.ui

import android.app.Activity
import android.content.Intent
import android.os.Looper
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelectable
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.core.Clock
import app.livecaster.core.LiveCasterJson
import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatConnection
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.companion.CompanionClient
import app.livecaster.core.companion.CompanionCommand
import app.livecaster.core.companion.CompanionCredential
import app.livecaster.core.companion.CompanionEnd
import app.livecaster.core.companion.CompanionHost
import app.livecaster.core.companion.CompanionStatus
import app.livecaster.core.companion.CompanionTicket
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.ThermalStatus
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.metrics.SessionHeader
import app.livecaster.core.metrics.SessionSummary
import app.livecaster.core.profile.NetworkKind
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Makeup
import app.livecaster.core.scene.Opening
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.Stroke
import app.livecaster.core.scene.TextMotion
import app.livecaster.core.scene.addLayer
import app.livecaster.core.testdata.TestData
import app.livecaster.core.youtube.AdSchedule
import app.livecaster.core.youtube.AdStatus
import app.livecaster.core.youtube.AuthState
import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.BroadcastStatus
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.Moderator
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.PublicLive
import app.livecaster.core.youtube.Secret
import app.livecaster.data.HistoryStore
import app.livecaster.data.SessionStart
import app.livecaster.input.SpeechSupport
import app.livecaster.input.VideoSource
import app.livecaster.input.showsFeed
import app.livecaster.input.videoSource
import app.livecaster.input.withCaptions
import app.livecaster.live.Stage
import app.livecaster.live.StartRequest
import app.livecaster.media.EngineFailure
import app.livecaster.media.EngineProblems
import app.livecaster.media.InsetMode
import app.livecaster.media.InsetState
import app.livecaster.media.MicDevice
import app.livecaster.media.PhotoReason
import app.livecaster.scene.PipShape
import app.livecaster.scene.shape
import app.livecaster.scene.withPip
import app.livecaster.scene.withScene
import app.livecaster.showApp
import app.livecaster.store.BgmChoice
import app.livecaster.store.BgmTrack
import app.livecaster.store.Destination
import app.livecaster.store.ImportResult
import app.livecaster.store.Recap
import app.livecaster.store.SecretStore
import app.livecaster.stream.PublishFailure
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.RoborazziOptions
import com.github.takahirom.roborazzi.captureScreenRoboImage
import java.io.File
import java.util.Base64
import java.util.TimeZone
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

private const val MADE_WITH_YOUTUBE = "developed with YouTube（YouTube を開く）"

/** 小さめの端末の縦。画面写真は `-Pscreenshots` を付けたときだけ、`build/screenshots` に出る。 */
@Config(qualifiers = "ja-w360dp-h740dp-xhdpi")
class PortraitScreensTest : ScreensTest("portrait")

@Config(qualifiers = "ja-w740dp-h360dp-land-xhdpi")
class LandscapeScreensTest : ScreensTest("landscape")

@Config(qualifiers = "ja-w360dp-h740dp-xhdpi")
class LargeTextScreensTest : ScreensTest("large", fontScale = 1.6f)

/** どの画面も開けて、押すものが指で押せる大きさで、名前が付いていること。縦・横・文字の拡大で同じ道をたどる。 */
@RunWith(AndroidJUnit4::class)
abstract class ScreensTest(private val folder: String, private val fontScale: Float = 1f) {
    @get:Rule
    val rule = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())

    init {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Tokyo"))
    }

    @After
    fun stop() = scope.cancel()

    private fun launchApp(signIn: Boolean = false, remoteJson: String? = null, publicChat: Boolean = false, consented: Boolean = true, setup: suspend TestApp.() -> Unit = { }): Pair<TestApp, AppViewModel> {
        val clock = object : Clock {
            override fun monotonicMs() = SystemClock.uptimeMillis()

            override fun epochMs() = STARTED + SystemClock.uptimeMillis()
        }
        val app = TestApp(scope, Dispatchers.Main, signIn, remoteJson, clock, publicChat = publicChat, consented = consented)
        app.graph.start()
        scope.launch { app.setup() }
        rule.waitForIdle()
        val model = AppViewModel(app.graph)
        rule.waitForIdle()
        rule.showApp(model, fontScale)
        rule.waitForIdle()
        return app to model
    }

    @OptIn(ExperimentalRoborazziApi::class)
    private fun shot(name: String) {
        rule.waitForIdle()
        checkTouchTargets(name)
        captureScreenRoboImage(
            File(System.getProperty("roborazzi.output.dir"), "$folder/$name.png"),
            roborazziOptions = RoborazziOptions(recordOptions = RoborazziOptions.RecordOptions(resizeScale = 0.6)),
        )
    }

    /** 押せるものは、読み上げの名前を持ち、押せる範囲が 40dp 以上あること。 */
    private fun checkTouchTargets(screen: String) {
        rule.onAllNodes(hasClickAction()).fetchSemanticsNodes().forEach { node ->
            val config = node.config
            val name = (config.getOrNull(SemanticsProperties.ContentDescription).orEmpty() + config.getOrNull(SemanticsProperties.Text).orEmpty().map { it.text })
                .filter { it.isNotBlank() }
            val editable = config.contains(SemanticsActions.SetText)
            assertTrue(name.isNotEmpty() || editable, "$folder/$screen: 名前の無いボタンがある（${node.boundsInRoot}）")
            // 端で切れているもの（まだスクロールしていない行）は、切れる前の大きさで見る。
            val minimum = with(rule.density) { 40.dp.toPx() } - 1
            val touch = maxOf(node.touchBoundsInRoot.height, node.size.height.toFloat())
            assertTrue(touch >= minimum, "$folder/$screen: ${name.firstOrNull()} が小さい（${node.size}）")
        }
    }

    /** 時計を進める。1秒ごとの計測も、その分だけ回る。 */
    private fun pass(minutes: Long) {
        shadowOf(Looper.getMainLooper()).idleFor(minutes, TimeUnit.MINUTES)
        rule.mainClock.advanceTimeBy(1_500)
        rule.waitForIdle()
    }

    /** 一覧のコメントを触る。画面の外の行は、まだ作られていない。 */
    private fun comment(text: String) {
        rule.onNode(hasScrollToNodeAction()).performScrollToNode(hasText(text))
        rule.onNodeWithText(text).performClick()
    }

    private fun press(text: String) = rule.onAllNodesWithText(text)[0].performClick()

    /** 映すものの選択肢。幅が足りないときは短い名前になる。 */
    private fun source(name: String, short: String) =
        rule.onAllNodes((hasText(name) or hasText(short)) and isSelectable()).onFirst().performClick()

    /** 文字が大きいと画面の外へ出る項目は、送って見えるようにしてから押す。 */
    private fun reach(text: String) = rule.onAllNodesWithText(text)[0].performScrollTo().performClick()

    /** 規約への同意。同意するまで、許可もカメラも求めない。 */
    @Test
    fun consent() {
        val (app, model) = launchApp(signIn = true, consented = false)
        shot("00-consent")
        // 28日残すものを「残さない」と言わない。
        rule.onNodeWithText("投げ銭とメンバー加入だけは28日残します", substring = true).assertExists()
        assertEquals(null, model.account.value.channel, "同意の前には、チャンネルを読みに行かない")
        reach("プライバシーポリシー")
        rule.waitForIdle()
        rule.onNodeWithText("公開前の案です。", substring = true).assertExists()
        shot("00-privacy")
        rule.runOnUiThread { model.back() }
        rule.waitForIdle()
        press("同意して始める")
        rule.waitForIdle()
        assertEquals(app.graph.legal.version, runBlocking { app.graph.settings.data.first() }.consentVersion)
        rule.onNodeWithText("配信先を決める").assertExists()
        assertTrue(model.account.value.channel != null)
    }

    /** 設定から、規約・許可の取り消し方・YouTube のロゴに行ける。 */
    @Test
    fun legalInSettings() {
        val (_, model) = launchApp(signIn = true)
        rule.runOnUiThread { model.open(Screen.Settings) }
        rule.waitForIdle()
        rule.onNodeWithText("Google のプライバシーポリシー").performScrollTo()
        shot("08-legal")
        rule.onNodeWithContentDescription(MADE_WITH_YOUTUBE).performScrollTo()
        shot("08-logo")
        rule.onNodeWithText("許可の取り消し方").performScrollTo().performClick()
        shot("09-revoke")
    }

    @Test
    fun preparing() {
        val (app, model) = launchApp()
        shot("01-first")
        press("配信先を決める")
        shot("02-stream-key")
        rule.runOnUiThread { rule.activity.onBackPressedDispatcher.onBackPressed() }
        scope.launch { app.graph.keys.save(Secret("abcd-efgh-1234")) }
        shot("03-ready")
        press("場面")
        shot("04-scenes")
        rule.runOnUiThread { rule.activity.onBackPressedDispatcher.onBackPressed() }
        rule.waitForIdle()
        press("補正")
        shot("05-effects")
        reach("愛らしく")
        reach("顔の形")
        reach("小顔 85")
        shot("05-effects-shape")
        reach("メイク")
        shot("05-effects-makeup")
        rule.runOnUiThread { rule.activity.onBackPressedDispatcher.onBackPressed() }
        rule.waitForIdle()
        press("ほか")
        shot("06-more")
        // 端末内の認識が無いので、項目そのものを出さない。
        rule.onNodeWithText("字幕").assertDoesNotExist()
    }

    @Test
    fun preparingWithAccount() {
        val (app, _) = launchApp(signIn = true)
        app.device.state.value = app.device.state.value.copy(batteryC = 41.5f, batteryPercent = 18, network = NetworkKind.CELLULAR, thermal = ThermalStatus.MODERATE)
        rule.waitForIdle()
        shot("10-account")
        rule.onNodeWithText("コミュニティ ガイドライン", substring = true).assertDoesNotExist()
        press("配信先を決める")
        shot("11-destination")
        rule.onNodeWithContentDescription(MADE_WITH_YOUTUBE).assertExists()
    }

    /** ログインして始めるときは、ボタンのそばに YouTube の規約の確約を出す。 */
    @Test
    fun readyWithAccount() {
        val (app, _) = launchApp(signIn = true) { change { it.copy(title = "川沿いを歩く", madeForKids = false) } }
        rule.waitForIdle()
        rule.onNodeWithText("コミュニティ ガイドライン", substring = true).assertExists()
        shot("13-ready-account")
        app.auth!!.state.value = AuthState.SIGNED_OUT
        press("配信先を決める")
        rule.onNodeWithText("Google でログイン").assertExists()
        shot("14-sign-in")
    }

    @Test
    fun startFailures() {
        val (app, _) = launchApp { graph.keys.save(Secret("abcd-efgh-1234")) }
        app.parts.nextPublishFailure = PublishFailure.REJECTED
        app.controllerStart()
        shot("12-rejected")
    }

    private fun TestApp.controllerStart() {
        rule.waitForIdle()
        graph.controller.start(StartRequest.StreamKey)
        rule.waitForIdle()
    }

    private fun liveWithComments(): Pair<TestApp, AppViewModel> {
        val (app, model) = launchApp(signIn = true)
        app.api!!.viewers = 128
        app.graph.controller.start(StartRequest.NewBroadcast("川沿いを歩く", Privacy.UNLISTED, madeForKids = false))
        rule.waitForIdle()
        app.parts.chat!!.receive(*COMMENTS)
        pass(minutes = 83)
        return app to model
    }

    @Test
    fun live() {
        val (app, model) = liveWithComments()
        rule.mainClock.advanceTimeBy(1_500)
        shot("20-live")
        rule.onNodeWithContentDescription("developed with YouTube（コメントを開く）").assertExists()
        press("ほか")
        shot("21-more")
        rule.runOnUiThread { rule.activity.onBackPressedDispatcher.onBackPressed() }
        rule.waitForIdle()
        app.device.state.value = app.device.state.value.copy(online = false, inCall = true)
        app.parts.publisher!!.lose()
        shot("22-lost")
        app.device.state.value = app.device.state.value.copy(online = true, inCall = false)
        app.parts.publisher!!.connected(reconnects = 1)
        rule.waitForIdle()
        model.open(Screen.Comments)
        shot("23-comments")
        rule.onNodeWithContentDescription(MADE_WITH_YOUTUBE).assertExists()
        rule.onNodeWithText("その橋の名前を知りたいです", substring = true).performScrollTo().performClick()
        shot("24-comment-menu")
    }

    @Test
    fun suspiciousComments() {
        val (app, model) = liveWithComments()
        repeat(5) { app.parts.chat!!.receive(ChatEvent.Text("s$it", STARTED, ChatAuthor("cx", "視聴者X"), "チャンネル登録してね")) }
        rule.waitForIdle()
        model.open(Screen.Comments)
        rule.waitForIdle()
        press("迷惑かも 2")
        shot("34-suspects")
        rule.onAllNodesWithText("チャンネル登録してね", substring = true)[0].performClick()
        shot("35-suspect-menu")
        rule.onNodeWithText("迷惑ではない").performScrollTo().performClick()
        rule.waitForIdle()
        rule.onNodeWithText("迷惑かも 1").assertExists()
    }

    @Test
    fun oneCameraAtATime() {
        val (app, _) = launchApp { graph.keys.save(Secret("abcd-efgh-1234")) }
        app.parts.engine.capabilities = app.parts.engine.capabilities.let { it.copy(cameras = it.cameras.take(1)) }
        press("場面")
        shot("36-one-camera")
        rule.onNodeWithText("カメラが1つしかありません", substring = true).assertExists()
    }

    /** OS が前後同時に対応と言わない端末でも、小窓を置ける。写真のときは、理由と撮り直しを出す。 */
    @Test
    fun insetAsPhoto() {
        val (app, _) = launchApp { graph.keys.save(Secret("abcd-efgh-1234")) }
        app.parts.engine.capabilities = app.parts.engine.capabilities.copy(frontAndBackTogether = false)
        press("場面")
        rule.onNodeWithText("もう1つのカメラを小窓で映す").performClick()
        rule.waitForIdle()
        app.parts.engine.inset.value = InsetState(InsetMode.PHOTO, PhotoReason.WIDE, photoAtMs = app.parts.clock.monotonicMs(), shotMs = 1_380)
        rule.waitForIdle()
        shot("36b-inset")
        rule.onNodeWithText("1xに戻すと動きます", substring = true).assertExists()
        rule.onNodeWithText("約1.4秒", substring = true).performClick()
        assertEquals(1, app.parts.engine.insetRefreshes)
        rule.onNodeWithText("丸").performClick()
        rule.waitForIdle()
        val pip = app.parts.engine.scene!!.layers.filterIsInstance<Layer.CameraPip>().single()
        assertEquals(PipShape.ROUND, pip.shape(Orientation.PORTRAIT))
    }

    /** 小窓が写真になったら、板を開かなくても理由と直す操作が分かる。広角は、準備でも配信中でも1xで抜けられる。 */
    @Test
    fun insetNotices() {
        val (app, model) = launchApp { graph.keys.save(Secret("abcd-efgh-1234")) }
        val engine = app.parts.engine
        model.changeScenes { it.withScene(it.active.withPip(true)) }
        rule.waitForIdle()
        fun photo(reason: PhotoReason) {
            engine.inset.value = InsetState(InsetMode.PHOTO, reason, photoAtMs = app.parts.clock.monotonicMs(), shotMs = 1_380)
            rule.waitForIdle()
        }
        fun widens() {
            press("0.5x")
            assertEquals(0.5f, engine.camera.zoom)
            photo(PhotoReason.WIDE)
            rule.onNodeWithText("広く写しているので、小窓は写真です", substring = true).assertExists()
            press("1xに戻す")
            assertEquals(1f, engine.camera.zoom)
        }
        widens()
        shot("36c-inset-wide")
        // 文字を大きくしても、知らせが倍率のボタンを隠さない。
        val notice = rule.onNodeWithText("広く写しているので、小窓は写真です", substring = true).fetchSemanticsNode().boundsInRoot
        assertTrue(rule.onNodeWithText("0.5x").fetchSemanticsNode().boundsInRoot.bottom <= notice.top)
        photo(PhotoReason.DEVICE)
        press("確かめ直す")
        assertEquals(1, engine.insetRechecks)

        app.controllerStart()
        widens()
        photo(PhotoReason.UNPROVEN)
        rule.onNodeWithText("次は、配信を始める前に小窓を入れてください", substring = true).assertExists()
        shot("36d-inset-unproven")
        photo(PhotoReason.TROUBLE)
        rule.onNodeWithText("約1.4秒", substring = true).assertExists()
        press("撮り直す")
        assertEquals(1, engine.insetRefreshes)
        photo(PhotoReason.DEVICE)
        rule.onNodeWithText("確かめ直す").assertDoesNotExist()
    }

    /** 「補正前を見る」から、選んであるものを押し直しても、映像の補正が戻る。 */
    @Test
    fun comparingThenChoosingTheSameAgain() {
        val (app, model) = launchApp()
        press("補正")
        rule.waitForIdle()
        reach("愛らしく")
        rule.waitForIdle()
        val chosen = app.parts.engine.effects
        assertTrue(!chosen.isNeutral)
        press("補正前を見る")
        rule.waitForIdle()
        assertTrue(app.parts.engine.effects.isNeutral)
        reach("愛らしく")
        rule.waitForIdle()
        assertEquals(chosen, app.parts.engine.effects)
        rule.onNodeWithText("前のカメラの顔", substring = true).assertDoesNotExist()
        model.changeScenes { it.withScene(it.active.withPip(true)) }
        rule.waitForIdle()
        rule.onNodeWithText("補正は、前のカメラの顔に掛かります").assertExists()
        shot("05-effects-inset")
    }

    /** 熱の知らせは、配信画面・省電力・配信の状態で同じ文になり、何も落としていなければどこにも出ない。 */
    @Test
    fun heatNotices() {
        val (app, _) = launchApp {
            graph.keys.save(Secret("abcd-efgh-1234"))
            change { it.copy(effects = EffectSettings(makeup = Makeup("rose", 0.8f), smoothing = 0.5f)) }
        }
        app.controllerStart()
        fun heat(status: ThermalStatus) {
            app.device.state.value = app.device.state.value.copy(thermal = status)
            rule.waitForIdle()
        }
        fun everywhere(text: String?) {
            fun check() = if (text == null) {
                rule.onNodeWithText("本体が", substring = true).assertDoesNotExist()
            } else {
                rule.onNodeWithText(text, substring = true).assertExists()
            }
            check()
            press("省電力")
            rule.waitForIdle()
            check()
            shot("22b-heat-dim")
            rule.runOnUiThread { rule.activity.onBackPressedDispatcher.onBackPressed() }
            rule.waitForIdle()
            rule.onAllNodes(hasClickAction() and hasText("Mbps", substring = true))[0].performClick()
            rule.waitForIdle()
            if (text == null) check() else rule.onNodeWithText("${text}冷めると戻ります。").assertExists()
            rule.runOnUiThread { rule.activity.onBackPressedDispatcher.onBackPressed() }
            rule.waitForIdle()
        }
        heat(ThermalStatus.LIGHT)
        pass(minutes = 2)
        everywhere(null)
        heat(ThermalStatus.MODERATE)
        pass(minutes = 2)
        everywhere("本体が温まってきたので、メイクを止めています。")
        heat(ThermalStatus.SEVERE)
        shot("22c-heat")
        everywhere("本体が熱いので、24コマに下げ、メイク・肌の補正を止めています。")
    }

    /** コメントを読めないまま続いたら、古い一覧が残っていても分かる。 */
    @Test
    fun stalledComments() {
        val (app, model) = liveWithComments()
        val chat = app.parts.chat!!
        chat.state.value = chat.state.value.copy(connection = ChatConnection.RETRYING)
        rule.waitForIdle()
        rule.onNodeWithText("コメントを読み直しています", substring = true).assertDoesNotExist()
        pass(minutes = 1)
        rule.onNodeWithText("コメントを読み直しています。配信は続いています。").assertExists()
        model.open(Screen.Comments)
        rule.waitForIdle()
        rule.onNodeWithText("コメントを読み直しています。配信は続いています。").assertExists()
        shot("23b-stalled")
    }

    /** 顔の補正を動かせない端末では、準備でも配信中でもそう言う。カメラやマイクの不具合とは書かない。 */
    @Test
    fun faceModelFailed() {
        val (app, _) = launchApp { graph.keys.save(Secret("abcd-efgh-1234")) }
        val text = "この端末で顔の補正を動かせませんでした"
        app.parts.engine.problems.value = EngineProblems(setOf(EngineFailure.FACE))
        rule.waitForIdle()
        rule.onNodeWithText(text, substring = true).assertExists()
        app.controllerStart()
        rule.onNodeWithText(text, substring = true).assertExists()
        press("省電力")
        rule.waitForIdle()
        rule.onNodeWithText("カメラかマイクが止まっています").assertDoesNotExist()
    }

    /** 準備では軽く押すと入れ替え、引くと動く。 */
    @Test
    fun insetByFinger() {
        val (app, model) = launchApp { graph.keys.save(Secret("abcd-efgh-1234")) }
        model.changeScenes { it.withScene(it.active.withPip(true)) }
        rule.waitForIdle()
        fun pip() = app.parts.engine.scene!!.layers.filterIsInstance<Layer.CameraPip>().single()
        fun facing() = app.parts.engine.scene!!.layers.filterIsInstance<Layer.Camera>().single().facing
        val before = pip().frame
        rule.onNodeWithContentDescription("前のカメラの小窓").performTouchInput { click() }
        rule.waitForIdle()
        assertEquals(CameraFacing.FRONT, facing())
        assertEquals(before, pip().frame)
        rule.onNodeWithContentDescription("後ろのカメラの小窓").performTouchInput { swipe(center, center + Offset(-400f, 300f), 300) }
        rule.waitForIdle()
        assertEquals(CameraFacing.FRONT, facing())
        assertTrue(pip().frame.x < before.x && pip().frame.y > before.y)
        assertEquals(before.width, pip().frame.width, 0.001f)
    }

    /** 配信中は、引いただけでは動かず、押し続けてから動く。 */
    @Test
    fun insetByFingerWhileLive() {
        val (app, model) = launchApp { graph.keys.save(Secret("abcd-efgh-1234")) }
        model.changeScenes { it.withScene(it.active.withPip(true)) }
        app.controllerStart()
        rule.waitForIdle()
        fun pip() = app.parts.engine.scene!!.layers.filterIsInstance<Layer.CameraPip>().single()
        val before = pip().frame
        rule.onNodeWithContentDescription("前のカメラの小窓").performTouchInput { swipe(center, center + Offset(-300f, 200f), 300) }
        rule.waitForIdle()
        assertEquals(before, pip().frame)
        rule.onNodeWithContentDescription("前のカメラの小窓").performTouchInput {
            down(center)
            advanceEventTime(700)
            moveBy(Offset(-300f, 200f))
            up()
        }
        rule.waitForIdle()
        assertTrue(pip().frame.x < before.x && pip().frame.y > before.y)
    }

    @Test
    fun ending() {
        val (_, model) = liveWithComments()
        press("終了")
        shot("25-end")
        press("配信を終える")
        rule.waitForIdle()
        shot("26-recap")
        rule.runOnUiThread { model.back() }
        rule.runOnUiThread { model.open(Screen.Recaps) }
        shot("27-recaps")
    }

    @Test
    fun keyOnlyLiveAndDim() {
        val (app, _) = launchApp { graph.keys.save(Secret("abcd-efgh-1234")) }
        app.controllerStart()
        pass(minutes = 12)
        shot("28-live-key")
        press("省電力")
        shot("29-dim")
    }

    @Test
    fun sceneEditing() {
        val (app, model) = launchApp(signIn = true)
        scope.launch {
            app.graph.scenes.update {
                val portrait = it.active.orientation
                it.withScene(
                    it.active.addLayer(NewLayers.clock(portrait)).addLayer(NewLayers.text("朝の散歩")).addLayer(NewLayers.widget("https://example.com/w", portrait)),
                )
            }
        }
        rule.waitForIdle()
        model.open(Screen.Scenes)
        shot("30-scenes")
        rule.runOnUiThread { model.edit(app.graph.scenes.collection.value.active.id) }
        shot("31-editor")
        val text = model.editor.scene!!.layers.first { layerName(it) == "朝の散歩" }
        model.editor.select(text.id)
        shot("32-editor-text")
        model.editor.select(model.editor.scene!!.layers.last().id)
        shot("33-editor-widget")
    }

    private fun goBack() {
        rule.runOnUiThread { rule.activity.onBackPressedDispatcher.onBackPressed() }
        rule.waitForIdle()
    }

    /** カメラ・音・演出・描く（F-22〜F-29）。 */
    @Test
    fun liveMedia() {
        val (app, model) = liveWithComments()
        app.parts.engine.microphones.value += listOf(MicDevice("usb", MicDevice.Kind.USB, "Wireless GO II"), MicDevice("bt", MicDevice.Kind.BLUETOOTH, "イヤホン"))
        scope.launch {
            app.change { it.copy(bgm = BgmChoice(listOf(BgmTrack("content://a", "朝の散歩道"), BgmTrack("content://b", "とても長い名前の曲が入っていても一行に収まること")))) }
            app.graph.scenes.update { it.withScene(it.active.addLayer(NewLayers.alert(it.active.orientation))) }
        }
        press("ほか")
        press("カメラ")
        shot("60-camera")
        rule.runOnUiThread {
            app.graph.controller.focusAt(0.3f, 0.4f)
            app.graph.controller.setIso(400)
            app.graph.controller.setShutter(4_000_000)
        }
        shot("61-camera-manual")
        rule.onNodeWithText("画面いっぱい").performScrollTo()
        shot("62-camera-bottom")
        goBack()
        shot("63-focus-locked")
        press("ほか")
        press("音")
        shot("64-sound")
        rule.onNodeWithText("くり返す").performScrollTo()
        shot("65-sound-bgm")
        goBack()
        press("ほか")
        press("演出")
        shot("66-reactions")
        goBack()
        rule.runOnUiThread { model.controller.setCameraOff(true) }
        shot("67-camera-off")
        rule.runOnUiThread { model.controller.setCameraOff(false) }
        press("ほか")
        press("描く")
        rule.waitForIdle()
        rule.onNodeWithContentDescription("指で描くところ").performTouchInput {
            swipe(Offset(width * 0.2f, height * 0.3f), Offset(width * 0.8f, height * 0.5f))
        }
        rule.waitForIdle()
        assertEquals(1, app.graph.controller.status.value.drawing.size)
        shot("68-drawing")
        press("1つ戻す")
        rule.waitForIdle()
        assertTrue(app.graph.controller.status.value.drawing.isEmpty())
        rule.onNodeWithText("描き終える").performScrollToIfNeeded().performClick()
        rule.waitForIdle()
        rule.onNodeWithText("終了").assertExists()
    }

    /** 遅らせて送っているときの、始まり方と終え方（F-30）。 */
    @Test
    fun delayedStream() {
        val (app, _) = launchApp(signIn = true) { change { it.copy(delaySec = 60) } }
        app.graph.controller.start(StartRequest.NewBroadcast("川沿いを歩く", Privacy.UNLISTED, madeForKids = false))
        rule.waitForIdle()
        val clock = app.graph.parts.clock
        fun shoot() = app.parts.engine.sinks.forEach { it.onFrame(EncodedFrame(EncodedFrame.Kind.VIDEO, ByteArray(100) { 1 }, clock.monotonicMs() * 1_000, isKeyFrame = true)) }
        shoot()
        shadowOf(Looper.getMainLooper()).idleFor(20, TimeUnit.SECONDS)
        shoot()
        shadowOf(Looper.getMainLooper()).idleFor(1, TimeUnit.SECONDS)
        shot("69-delay-waiting")
        press("終了")
        shot("69b-delay-end")
        press("残りを送ってから終える")
        shadowOf(Looper.getMainLooper()).idleFor(5, TimeUnit.SECONDS)
        shot("69c-delay-rest")
        press("すぐ終える")
        rule.waitForIdle()
        assertEquals(Stage.PREPARING, app.graph.controller.status.value.stage)
    }

    private fun SemanticsNodeInteraction.performScrollToIfNeeded() = try {
        performScrollTo()
    } catch (_: AssertionError) {
        this
    }

    /** 素材・オープニング・新しい貼り付け。 */
    @Test
    fun mediaLayers() {
        val (app, model) = launchApp(signIn = true)
        val source = java.nio.file.Files.createTempDirectory("photos").toFile()
        fun file(name: String, body: ByteArray) = android.net.Uri.fromFile(File(source, name).apply { writeBytes(body) })
        val gif = checkNotNull(javaClass.getResource("/animated/moving.gif")).readBytes()
        var picture = ""
        var clip = ""
        rule.runOnUiThread { model.open(Screen.Library) }
        shot("70-library-empty")
        scope.launch {
            picture = (app.graph.assets.importImage(file("ひよこ.gif", gif)) as ImportResult.Done).id
            clip = (app.graph.assets.importVideo(file("川の動画.mp4", ByteArray(3_000_000) { 1 })) as ImportResult.Done).id
            app.graph.assets.importSound(file("始まりの曲.mp3", ByteArray(900_000) { 1 }))
            app.graph.scenes.update {
                val side = it.active.orientation
                it.withScene(
                    it.active
                        .addLayer(NewLayers.playlist(listOf(clip), side))
                        .addLayer(NewLayers.qr("https://example.com/", side))
                        .addLayer(NewLayers.comments(side))
                        .addLayer(NewLayers.text("右から左へ流れます").copy(motion = TextMotion.SCROLL))
                        .addLayer(NewLayers.drawing().copy(strokes = listOf(Stroke(listOf(0.2f, 0.2f, 0.5f, 0.3f, 0.8f, 0.2f), "#FFFF6B6B", 0.03f)))),
                ).withScene(Scene("intro", "始まり", side, listOf(NewLayers.image(picture, 1f, side)))).copy(opening = Opening("intro"))
            }
        }
        rule.waitForIdle()
        shot("71-library")
        rule.onNode(hasScrollToNodeAction()).performScrollToNode(hasContentDescription("ひよこを消す"))
        rule.onNodeWithContentDescription("ひよこを消す").performClick()
        shot("72-library-delete")
        press("やめる")
        model.open(Screen.Scenes)
        shot("73-scenes-opening")
        rule.onNode(hasScrollToNodeAction()).performScrollToNode(hasContentDescription("始まりの操作"))
        rule.onNodeWithContentDescription("始まりの操作").performClick()
        rule.waitForIdle()
        press("オープニングにする")
        shot("74-opening")
        goBack()
        rule.runOnUiThread { model.edit(app.graph.scenes.collection.value.activeSceneId) }
        shot("75-editor-add")
        fun select(name: String, kind: (Layer) -> Boolean) {
            rule.runOnUiThread { model.editor.select(model.editor.scene!!.layers.first(kind).id) }
            shot(name)
        }
        select("76-editor-playlist") { it is Layer.Playlist }
        select("77-editor-qr") { it is Layer.Qr }
        select("78-editor-comments") { it is Layer.Comments }
        select("79-editor-motion") { it is Layer.Text }
        select("80-editor-drawing") { it is Layer.Drawing }
        press("続きを描く")
        shot("81-editor-draw")
        rule.onNodeWithContentDescription("指で描くところ").performTouchInput { swipe(Offset(width * 0.2f, height * 0.6f), Offset(width * 0.8f, height * 0.7f)) }
        rule.waitForIdle()
        assertEquals(2, model.editor.scene!!.layers.firstNotNullOf { it as? Layer.Drawing }.strokes.size)
    }

    @Test
    fun settingsAndTheRest() {
        val (_, model) = launchApp(signIn = true, remoteJson = REMOTE)
        model.open(Screen.Settings)
        shot("40-settings")
        rule.onNodeWithText("解像度とコマ数").performScrollTo().performClick()
        shot("41-quality")
        rule.runOnUiThread { rule.activity.onBackPressedDispatcher.onBackPressed() }
        rule.waitForIdle()
        rule.onNodeWithText("配信を遅らせる").performScrollTo().performClick()
        press("60秒")
        shot("41c-delay")
        goBack()
        rule.onNodeWithText("圧縮の方式").performScrollTo().performClick()
        shot("41b-codec")
        goBack()
        rule.onNodeWithText("使っている部品").performScrollTo()
        shot("42-settings-bottom")
        model.open(Screen.Notices)
        shot("43-notices")
        model.open(Screen.SendFeedback)
        shot("44-feedback")
        model.open(Screen.Licenses)
        shot("45-licenses")
        rule.onNode(hasScrollToNodeAction()).performScrollToNode(hasText("Eigen（LiteRT の中）"))
    }

    /** 枠の設定と予約（F-31）。 */
    @Test
    fun setupAndPlans() {
        val (app, model) = launchApp(signIn = true) { change { it.copy(title = "川沿いを歩く", madeForKids = false) } }
        press("川沿いを歩く")
        rule.waitForIdle()
        rule.onNodeWithText("くわしい設定").performScrollTo()
        shot("100-destination")
        rule.onNodeWithText("くわしい設定").performClick()
        shot("101-setup")
        rule.onNodeWithText("選ぶ").performScrollTo().performClick()
        shot("102-category")
        press("旅行とイベント")
        rule.waitForIdle()
        rule.onNodeWithText("とても低い").performScrollTo().performClick()
        shot("103-setup-latency")
        assertEquals("19", model.settings.value!!.setup.categoryId)
        rule.runOnUiThread { model.back() }
        rule.runOnUiThread { model.open(Screen.Planned) }
        shot("104-no-plans")
        press("予約を作る")
        rule.onNodeWithText("説明・サムネイルなど").performScrollTo().performClick()
        rule.waitForIdle()
        rule.runOnUiThread { model.back() }
        shot("105-plan")
        rule.onNodeWithText("12月30日", substring = true).performScrollTo().performClick()
        shot("107-date")
        press("やめる")
        press("15:00")
        shot("108-time")
        press("やめる")
        rule.onNodeWithText("予約する").performScrollTo().performClick()
        rule.waitForIdle()
        assertEquals("playback ULTRA_LOW true", app.parts.studio!!.calls.first { it.startsWith("playback") })
        rule.runOnUiThread { model.messageShown() }
        shot("106-planned")
        assertEquals("川沿いを歩く", app.api!!.created.single().title)
        press("始める")
        rule.waitForIdle()
        assertEquals("broadcast-1", app.graph.controller.status.value.broadcast?.id)
    }

    /** 広告・高評価・ギフト・管理者（F-32〜F-34）。 */
    @Test
    fun liveStudio() {
        val (app, model) = launchApp(signIn = true)
        val studio = app.parts.studio!!
        studio.ads = AdStatus(on = true, schedule = AdSchedule.Off)
        studio.likes = 34
        studio.refused["thumbnail"] = LiveApiError.FORBIDDEN
        studio.moderators += Moderator("m1", "c9", "モデレーター")
        app.picture = Base64.getDecoder().decode(PICTURE)
        app.api!!.viewers = 128
        val thumbnail = File.createTempFile("thumbnail", ".jpg").apply { writeBytes(ByteArray(100)) }
        app.graph.controller.start(StartRequest.NewBroadcast("川沿いを歩く", Privacy.UNLISTED, madeForKids = false, thumbnail = thumbnail))
        rule.waitForIdle()
        val author = ChatAuthor("c7", "視聴者D")
        app.parts.chat!!.receive(
            *COMMENTS,
            ChatEvent.Gift("g1", STARTED, author, "花束", jewels = 100, comboCount = 3, imageUrl = "https://example.invalid/gift.png"),
            ChatEvent.Gift("g2", STARTED, author, "風船", jewels = 20),
            ChatEvent.MembershipGift("g3", STARTED, author, count = 5, level = "応援"),
        )
        pass(minutes = 2)
        shot("110-live")
        press("ほか")
        rule.waitForIdle()
        shot("111-more")
        press("広告")
        rule.waitForIdle()
        shot("111-ads")
        rule.onNodeWithText("いま広告を入れる").performScrollTo().performClick()
        rule.onNodeWithText("30分").performScrollTo().performClick()
        rule.waitForIdle()
        assertTrue("insertAd" in studio.calls && "schedule Every(seconds=1800)" in studio.calls)
        rule.onAllNodesWithText("広告を入れました").onLast().assertExists()
        rule.runOnUiThread { rule.activity.onBackPressedDispatcher.onBackPressed() }
        rule.runOnUiThread { model.messageShown() }
        rule.runOnUiThread { model.open(Screen.Comments) }
        shot("112-gifts")
        comment("今日は晴れてますね")
        rule.waitForIdle()
        rule.onAllNodesWithText("として操作します", substring = true).onLast().assertExists()
        rule.onNodeWithText("一時停止").performScrollTo().performClick()
        shot("113-restrict")
        reach("10分")
        rule.waitForIdle()
        assertEquals("c2" to 600L, app.api.banned.single())
        comment("おはようございます")
        rule.waitForIdle()
        rule.onNodeWithText("モデレーターにする").performScrollTo().performClick()
        shot("114-appoint")
        rule.onAllNodesWithText("モデレーターにする").onLast().performClick()
        rule.waitForIdle()
        assertTrue("appoint c1" in studio.calls)
        rule.runOnUiThread { model.messageShown() }
        rule.runOnUiThread { model.open(Screen.Restrictions) }
        shot("115-moderation")
        rule.onAllNodesWithText("外す")[0].performScrollTo().performClick()
        rule.waitForIdle()
        rule.onAllNodesWithText("外す").onLast().performClick()
        rule.waitForIdle()
        assertTrue(studio.calls.any { it.startsWith("dismiss") })
    }

    /** 収益化していないチャンネルには、広告の項目を出さない（F-32）。 */
    @Test
    fun noAdsWithoutMonetization() {
        liveWithComments()
        press("ほか")
        rule.waitForIdle()
        rule.onNodeWithText("広告").assertDoesNotExist()
    }

    /** ログインなしで、URL からコメントを読む（F-35）。 */
    @Test
    fun publicChat() {
        val (app, _) = launchApp(publicChat = true) { graph.keys.save(Secret("abcd-efgh-1234")) }
        app.parts.publicChat!!.lives["https://youtu.be/abc"] = PublicLive("abc", "川沿いを歩く", "chat-9", concurrentViewers = 12)
        app.controllerStart()
        shot("120-live-key")
        press("コメントを読む")
        rule.waitForIdle()
        rule.onNode(hasSetTextAction()).performTextInput("ちがうもの")
        press("読む")
        shot("121-not-found")
        rule.onNode(hasSetTextAction()).performTextReplacement("https://youtu.be/abc")
        press("読む")
        rule.waitForIdle()
        app.parts.chat!!.receive(*COMMENTS)
        shot("122-reading")
        press("ほか")
        rule.waitForIdle()
        press("コメント")
        shot("123-comments")
        comment("おはようございます")
        shot("124-comment-menu")
        rule.onNodeWithText("コメントを消す").assertDoesNotExist()
        // ログインしていなくても、隠す・報告するはできる。
        rule.onNodeWithText("YouTube に報告する").performScrollTo().performClick()
        shot("125-report")
        press("やめる")
        rule.onNodeWithText("この人を隠す").performScrollTo().performClick()
        rule.waitForIdle()
        rule.onNodeWithText("おはようございます").assertDoesNotExist()
        rule.onNodeWithContentDescription("コメントの管理").performClick()
        shot("126-hidden")
        press("戻す")
        rule.waitForIdle()
        assertTrue(app.parts.chat.hidden.value.isEmpty())
    }

    /** 2時間の配信を、始めから終わりまで記録する。 */
    private suspend fun TestApp.rememberTwoHours() {
        val from = STARTED - 7_200_000
        var now = from
        val header = SessionHeader(sessionId = "r1", startedAtEpochMs = from, deviceModel = "TEST-1", osVersion = "36", appVersion = "1.0")
        val store = HistoryStore(context, directory, graph.recordingDirectory, Dispatchers.Main) { now }
        val record = store.begin(
            SessionStart(header, Destination.ACCOUNT, Orientation.PORTRAIT, QualityTarget(), "川沿いを歩く", Broadcast("r1", "川沿いを歩く", Privacy.PUBLIC, BroadcastStatus.LIVE)),
        )
        val someone = ChatAuthor("c1", "視聴者A")
        repeat(120) { minute ->
            now = from + minute * 60_000L
            record.statistics(viewers = 40 + (170 * kotlin.math.sin(minute / 40.0)).toLong().coerceAtLeast(0) + minute % 5, likes = minute * 3L / 4)
            val count = 6 + (minute * 7) % 11 + if (minute in 58..64) 25 else 0
            record.chat(List(count) { ChatEvent.Text("$minute-$it", now, someone, "") })
        }
        fun paid(id: Int, micros: Long, currency: String) = ChatEvent.SuperChat("s$id", from + id * 600_000L, someone, ChatAmount(micros, currency, ""), 2)
        record.chat(List(9) { paid(it, 1_388_000_000, "JPY") } + List(2) { paid(9 + it, 7_750_000, "USD") })
        record.chat(List(3) { ChatEvent.NewMember("m$it", from + it * 60_000L, someone) } + ChatEvent.MembershipGift("g1", from, someone, count = 5) + ChatEvent.Gift("j1", from, someone, "花束", 420))
        val summary = SessionSummary(
            header = header,
            durationMs = 7_200_000,
            sampleCount = 7_200,
            averageKbps = 6_100,
            averageFps = 30f,
            disconnects = 0,
            disconnectedMs = 0,
            droppedByEncoder = 0,
            droppedByNetwork = 0,
        )
        record.finish(Recap(summary = summary))
        graph.controller.forgetExpired()
    }

    /** 移り変わりと履歴（F-34）。 */
    @Test
    fun history() {
        val (app, model) = launchApp(signIn = true) {
            rememberTwoHours()
            api!!.put(Broadcast("p1", "先週の夜の散歩", Privacy.PUBLIC, BroadcastStatus.COMPLETE, actualStartMs = STARTED - 7 * 86_400_000L))
        }
        model.open(Screen.Recaps)
        shot("130-history")
        rule.onNodeWithText("先週の夜の散歩").assertExists()
        press("川沿いを歩く")
        rule.waitForIdle()
        rule.onNodeWithText("見ている人").performScrollTo()
        shot("131-insights")
        rule.onNodeWithText("このアプリで受け取った分です。", substring = true).performScrollTo()
        shot("132-insights-money")
    }

    /** この端末のデータを消す（仕様8章）。 */
    @Test
    fun erasing() {
        val (app, model) = launchApp(signIn = true) {
            graph.keys.save(Secret("abcd-efgh-1234"))
            rememberTwoHours()
        }
        model.open(Screen.Settings)
        rule.waitForIdle()
        reach("YouTube のデータを消す")
        shot("133-erase-youtube")
        press("消す")
        rule.waitForIdle()
        val recap = model.recaps.value.single()
        assertEquals(null, recap.watchUrl)
        assertEquals(null, recap.insights)
        rule.onNodeWithText("YouTube のデータを消しました", substring = true).assertExists()

        reach("この端末のデータを消す")
        shot("134-erase-everything")
        press("全部消す")
        rule.waitForIdle()
        assertEquals(1, app.erased)
        assertEquals(AuthState.SIGNED_OUT, app.auth!!.state.value)

        // 配信中は、消す前に終えてもらう。
        app.erased = 0
        app.controllerStart()
        rule.runOnUiThread { model.eraseEverything() }
        rule.waitForIdle()
        assertEquals(0, app.erased)
    }

    @Test
    fun switchingTheChannel() {
        val (app, _) = launchApp(signIn = true)
        press("配信先を決める")
        rule.waitForIdle()
        rule.onAllNodesWithText("切替").onLast().performClick()
        rule.waitForIdle()
        assertEquals(1, app.auth!!.switches)
        rule.onNodeWithText("テストのチャンネル").assertExists()
    }

    @Test
    fun externalCamera() {
        val (app, model) = launchApp {
            graph.keys.save(Secret("abcd-efgh-1234"))
            // 前に使ったときの合言葉は、入れ直してもそのまま。
            assertTrue(data.secrets.write(SecretStore.CAMERA_KEY, "K7PMX4RT"))
        }
        press("ほか")
        rule.onNodeWithText("外部カメラ").performScrollTo().performClick()
        shot("60-external-off")
        press("外部カメラを使う")
        waitFor("K7PMX4RT")
        waitFor("rtmp://192.168.1.20")
        shot("61-external")
        rule.onNodeWithText("いまの場面に入れる").performScrollTo().performClick()
        rule.waitForIdle()
        assertTrue(app.graph.scenes.collection.value.active.showsFeed(FeedSource.EXTERNAL_CAMERA))
        app.network.allowed = false
        rule.runOnUiThread { model.back() }
        rule.waitForIdle()
        rule.runOnUiThread { model.open(Screen.ExternalCamera) }
        shot("62-external-permission")
        app.network.allowed = true
        app.controllerStart()
        app.parts.engine.problems.value = EngineProblems(setOf(EngineFailure.FEED))
        rule.runOnUiThread { model.home() }
        shot("63-external-lost")
        scope.launch { app.change { it.copy(externalCamera = false) } }
        rule.waitForIdle()
    }

    /** 準備の画面で画面を選んで始めると、許可をこちらから1度だけ尋ね、カメラへは1回で戻れる。 */
    @Test
    fun gameStream() {
        val (app, model) = launchApp { graph.keys.save(Secret("abcd-efgh-1234")) }
        source("画面・ゲーム", "画面")
        rule.waitForIdle()
        assertEquals(VideoSource.SCREEN, model.scenes.value.active.videoSource)
        shot("64b-game-prepare")
        // 横向きのゲームに合わせて向きを変えても、全面のカメラに戻らない。
        press("縦")
        rule.waitForIdle()
        assertEquals(VideoSource.SCREEN, model.scenes.value.active.videoSource)
        press("横")
        rule.waitForIdle()
        app.controllerStart()
        rule.waitForIdle()
        assertEquals(false, model.mayAskForScreen(), "始めたら、すぐに許可を尋ねる")
        rule.runOnUiThread { model.shareScreen(Activity.RESULT_OK, Intent()) }
        rule.waitForIdle()
        shot("65b-game-live")
        rule.onNodeWithText("ゲームを開けます", substring = true).assertExists()
        rule.runOnUiThread { model.open(Screen.ScreenShare) }
        reach("流れるコメント")
        reach("時計")
        rule.waitForIdle()
        assertEquals(1, model.scenes.value.active.layers.count { it is Layer.Comments && it.visible })
        reach("時計")
        rule.waitForIdle()
        assertEquals(false, model.scenes.value.active.layers.single { it is Layer.Clock }.visible)
        shot("67b-game-overlays")
        rule.runOnUiThread { model.home() }
        press("場面")
        shot("66b-game-sources")
        source("前面カメラ", "前面")
        rule.waitForIdle()
        assertEquals(VideoSource.FRONT, model.scenes.value.active.videoSource)
        assertEquals(false, app.screen.opened!!.closed)
        source("画面・ゲーム", "画面")
        rule.waitForIdle()
        assertEquals(VideoSource.SCREEN, model.scenes.value.active.videoSource)
    }

    @Test
    fun screenShare() {
        val (app, model) = launchApp { graph.keys.save(Secret("abcd-efgh-1234")) }
        press("ほか")
        rule.onNodeWithText("画面の配信").performScrollTo().performClick()
        shot("64-screen-prepare")
        press("待機の絵を用意する")
        rule.waitForIdle()
        app.controllerStart()
        rule.runOnUiThread { model.open(Screen.ScreenShare) }
        shot("65-screen-live")
        rule.runOnUiThread { model.home() }
        shot("66-screen-not-yet")
        rule.runOnUiThread { model.shareScreen(Activity.RESULT_OK, Intent()) }
        rule.waitForIdle()
        model.open(Screen.ScreenShare)
        shot("67-screen-running")
        app.screen.opened!!.onStopped()
        rule.waitForIdle()
        rule.runOnUiThread { model.home() }
        shot("68-screen-interrupted")
    }

    @Test
    fun captions() {
        val (app, model) = launchApp {
            speech.support = SpeechSupport.DOWNLOADABLE
            graph.keys.save(Secret("abcd-efgh-1234"))
        }
        press("ほか")
        rule.waitForIdle()
        rule.onNodeWithText("字幕").performScrollTo()
        shot("70-captions-download")
        press("入れる")
        app.speech.support = SpeechSupport.READY
        rule.mainClock.advanceTimeBy(6_000)
        waitFor("話した言葉を")
        rule.onNodeWithText("字幕").performScrollTo().performClick()
        rule.waitForIdle()
        shot("71-captions-on")
        app.speech.sessions.last().listener.onPartial("次の角を曲がると")
        shadowOf(Looper.getMainLooper()).idleFor(1, TimeUnit.SECONDS)
        assertEquals("次の角を曲がると", app.parts.engine.overlay.caption)
        rule.runOnUiThread { model.edit(model.scenes.value.activeSceneId) }
        shot("72-captions-editor")
        scope.launch { app.graph.scenes.update { it.withScene(it.active.withCaptions(false)) } }
        rule.waitForIdle()
    }

    @Test
    fun companion() {
        val (app, model) = launchApp { graph.keys.save(Secret("abcd-efgh-1234")) }
        press("ほか")
        rule.onNodeWithText("リモコン").performScrollTo().performClick()
        shot("80-companion-off")
        press("別の端末から操作できるようにする")
        waitFor("192.168.1.20")
        waitFor("合言葉")
        shot("81-companion-code")
        val shown = app.graph.companion.state.value
        val side = object : CompanionClient.Listener {
            override fun onTicket(ticket: CompanionTicket) = Unit

            override fun onStatus(status: CompanionStatus) = Unit

            override fun onEnd(end: CompanionEnd) = Unit
        }
        CompanionClient("127.0.0.1", shown.address!!.substringAfter(':').toInt(), CompanionCredential.Code(shown.code!!.code), "手元の端末", side).use {
            waitFor("手元の端末")
            shot("82-companion-connected")
        }
        waitFor("つないでいる端末はありません")
        press("別の端末から操作できるようにする")
        rule.waitForIdle()
        rule.runOnUiThread { model.home() }
        rule.waitForIdle()
    }

    @Test
    fun companionRemote() {
        val (_, model) = launchApp()
        model.open(Screen.Settings)
        rule.onNodeWithText("リモコンとして使う").performScrollTo().performClick()
        shot("83-remote-form")
        val commands = CopyOnWriteArrayList<CompanionCommand>()
        val listener = object : CompanionHost.Listener {
            override fun onCommand(command: CompanionCommand) {
                commands += command
            }

            override fun onRemotes(names: List<String>) = Unit

            override fun onCodeGone(used: Boolean) = Unit
        }
        val clock = object : Clock {
            override fun monotonicMs() = 0L

            override fun epochMs() = 0L
        }
        CompanionHost({ true }, clock, listener, ports = listOf(0)).use { host ->
            host.publish(LiveCasterJson.decodeFromString(CompanionStatus.serializer(), TestData.text("companion/status.json")))
            rule.onNodeWithText("アドレス").performTextInput("127.0.0.1:${host.port}")
            rule.onNodeWithText("合言葉").performTextInput("aaaaaaaa")
            rule.onNodeWithText("つなぐ").performScrollTo().performClick()
            waitFor("合言葉が違うか")
            shot("84-remote-wrong")
            rule.onNodeWithText("合言葉").performTextReplacement(host.newCode().code)
            rule.onNodeWithText("つなぐ").performScrollTo().performClick()
            waitFor("配信中")
            shot("85-remote")
            press("マイク")
            rule.onNodeWithText("待機").performScrollTo().performClick()
            rule.onNodeWithText("画像").performScrollTo().performClick()
            rule.onNodeWithText("配信を終える").performScrollTo()
            shot("86-remote-bottom")
            press("配信を終える")
            press("終える")
            rule.waitUntil(WAIT_MS) { commands.size == 4 }
            assertEquals(
                listOf(CompanionCommand.MicMuted(true), CompanionCommand.SwitchScene("wait"), CompanionCommand.ShowLayer("logo", false), CompanionCommand.EndLive),
                commands.toList(),
            )
            host.disconnectAll()
            waitFor("つなぎ直しています")
            shot("87-remote-reconnecting")
        }
        rule.runOnUiThread { model.home() }
        rule.waitForIdle()
    }

    private fun waitFor(text: String) = rule.waitUntil(WAIT_MS) {
        shadowOf(Looper.getMainLooper()).idle()
        rule.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty()
    }

    @Test
    fun permission() {
        val clock = object : Clock {
            override fun monotonicMs() = 0L

            override fun epochMs() = 0L
        }
        val app = TestApp(scope, Dispatchers.Main, clock = clock)
        app.device.allowed = false
        rule.showApp(AppViewModel(app.graph), fontScale)
        shot("50-permission")
    }

    private companion object {
        /** 本物のソケットをはさむ場面がある。混んだ機械でも待てる長さ。 */
        const val WAIT_MS = 20_000L

        const val STARTED = 1_798_606_800_000
        const val REMOTE = """{"version":1,"notices":[{"id":"n1","date":"2027-01-15","title":"録画の分割ができるようになりました","body":"設定の「ファイルを分ける長さ」から選べます。","url":"https://example.com/"}]}"""

        val COMMENTS = arrayOf(
            comment("1", "視聴者A", "おはようございます"),
            comment("2", "視聴者B", "今日は晴れてますね", member = true),
            ChatEvent.SuperChat("3", STARTED, ChatAuthor("c3", "視聴者C"), ChatAmount(1_000_000_000, "JPY", "￥1,000"), text = "おいしいものを食べてください", tier = 4),
            comment("4", "モデレーター", "風の音は大丈夫です", moderator = true),
            comment("5", "とても長い名前を付けている視聴者さんの表示名", "その橋の名前を知りたいです。前に行ったことがある気がするんですが、川の名前も思い出せなくて"),
        )

        /** 1画素だけの PNG。 */
        const val PICTURE = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

        fun comment(id: String, name: String, text: String, member: Boolean = false, moderator: Boolean = false) =
            ChatEvent.Text(id, STARTED, ChatAuthor("c$id", name, isMember = member, isModerator = moderator), text)
    }
}
