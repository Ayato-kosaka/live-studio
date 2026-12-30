package app.livecaster.ui

import android.app.Activity
import android.content.Intent
import android.os.Looper
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.core.Clock
import app.livecaster.core.LiveCasterJson
import app.livecaster.core.companion.CompanionClient
import app.livecaster.core.companion.CompanionCommand
import app.livecaster.core.companion.CompanionCredential
import app.livecaster.core.companion.CompanionEnd
import app.livecaster.core.companion.CompanionHost
import app.livecaster.core.companion.CompanionStatus
import app.livecaster.core.companion.CompanionTicket
import app.livecaster.core.testdata.TestData
import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.control.ThermalStatus
import app.livecaster.core.profile.NetworkKind
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.Secret
import app.livecaster.live.StartRequest
import app.livecaster.core.scene.addLayer
import app.livecaster.core.scene.FeedSource
import app.livecaster.input.SpeechSupport
import app.livecaster.input.showsFeed
import app.livecaster.input.withCaptions
import app.livecaster.media.EngineFailure
import app.livecaster.media.EngineProblems
import app.livecaster.scene.withScene
import app.livecaster.showApp
import app.livecaster.stream.PublishFailure
import com.github.takahirom.roborazzi.ExperimentalRoborazziApi
import com.github.takahirom.roborazzi.RoborazziOptions
import com.github.takahirom.roborazzi.captureScreenRoboImage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.io.File
import java.util.TimeZone
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import kotlin.test.assertEquals
import kotlin.test.assertTrue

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

    private fun launchApp(signIn: Boolean = false, remoteJson: String? = null, setup: suspend TestApp.() -> Unit = { }): Pair<TestApp, AppViewModel> {
        val clock = object : Clock {
            override fun monotonicMs() = SystemClock.uptimeMillis()

            override fun epochMs() = STARTED + SystemClock.uptimeMillis()
        }
        val app = TestApp(scope, Dispatchers.Main, signIn, remoteJson, clock)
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

    private fun press(text: String) = rule.onAllNodesWithText(text)[0].performClick()

    /** 文字が大きいと画面の外へ出る項目は、送って見えるようにしてから押す。 */
    private fun reach(text: String) = rule.onAllNodesWithText(text)[0].performScrollTo().performClick()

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
        reach("小顔 60")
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
        press("配信先を決める")
        shot("11-destination")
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
        app.parts.engine.capabilities = app.parts.engine.capabilities.copy(frontAndBackTogether = false)
        press("場面")
        shot("36-one-camera")
        rule.onNodeWithText("この端末では使えません", substring = true).assertExists()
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

    @Test
    fun settingsAndTheRest() {
        val (_, model) = launchApp(signIn = true, remoteJson = REMOTE)
        model.open(Screen.Settings)
        shot("40-settings")
        rule.onNodeWithText("解像度とコマ数").performScrollTo().performClick()
        shot("41-quality")
        rule.runOnUiThread { rule.activity.onBackPressedDispatcher.onBackPressed() }
        rule.waitForIdle()
        rule.onNodeWithText("使っている部品").performScrollTo()
        shot("42-settings-bottom")
        model.open(Screen.Notices)
        shot("43-notices")
        model.open(Screen.SendFeedback)
        shot("44-feedback")
        model.open(Screen.Licenses)
        shot("45-licenses")
    }

    @Test
    fun externalCamera() {
        val (app, model) = launchApp { graph.keys.save(Secret("abcd-efgh-1234")) }
        press("ほか")
        rule.onNodeWithText("外部カメラ").performScrollTo().performClick()
        shot("60-external-off")
        press("外部カメラを使う")
        scope.launch { app.change { it.copy(externalCameraKey = "K7PMX4RT") } }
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
            rule.waitUntil(5_000) { commands.size == 4 }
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

    private fun waitFor(text: String) = rule.waitUntil(5_000) {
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
        const val STARTED = 1_798_606_800_000
        const val REMOTE = """{"version":1,"notices":[{"id":"n1","date":"2027-01-15","title":"録画の分割ができるようになりました","body":"設定の「ファイルを分ける長さ」から選べます。","url":"https://example.com/"}]}"""

        val COMMENTS = arrayOf(
            comment("1", "視聴者A", "おはようございます"),
            comment("2", "視聴者B", "今日は晴れてますね", member = true),
            ChatEvent.SuperChat("3", STARTED, ChatAuthor("c3", "視聴者C"), ChatAmount(1_000_000_000, "JPY", "￥1,000"), text = "おいしいものを食べてください", tier = 4),
            comment("4", "モデレーター", "風の音は大丈夫です", moderator = true),
            comment("5", "とても長い名前を付けている視聴者さんの表示名", "その橋の名前を知りたいです。前に行ったことがある気がするんですが、川の名前も思い出せなくて"),
        )

        fun comment(id: String, name: String, text: String, member: Boolean = false, moderator: Boolean = false) =
            ChatEvent.Text(id, STARTED, ChatAuthor("c$id", name, isMember = member, isModerator = moderator), text)
    }
}
