package app.livecaster

import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isEnabled
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.core.Clock
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.youtube.BroadcastStatus
import app.livecaster.ui.AppViewModel
import app.livecaster.ui.Screen
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** 仕様7章の E2E の道を、画面を押して通しでたどる。カメラと YouTube は仮の部品。JVM と端末の両方で動く。 */
@RunWith(AndroidJUnit4::class)
class LiveFlowTest {
    @get:Rule
    val rule = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())

    @After
    fun stop() = scope.cancel()

    private fun launchApp(signIn: Boolean): Pair<TestApp, AppViewModel> {
        val clock = object : Clock {
            override fun monotonicMs() = SystemClock.elapsedRealtime()

            override fun epochMs() = System.currentTimeMillis()
        }
        val app = TestApp(scope, Dispatchers.Main, signIn, clock = clock)
        val model = rule.runOnUiThread {
            app.graph.start()
            AppViewModel(app.graph)
        }
        rule.showApp(model)
        return app to model
    }

    private fun waitFor(text: String) =
        rule.waitUntil(TIMEOUT_MS) { rule.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }

    private fun press(text: String) {
        waitFor(text)
        rule.onAllNodesWithText(text).onFirst().performClick()
        rule.waitForIdle()
    }

    @Test
    fun fromPreparationToTheRecap() {
        val (app, model) = launchApp(signIn = true)

        press("配信先を決める")
        waitFor("決める")
        rule.onNode(hasSetTextAction()).performTextInput("朝の散歩")
        rule.onNodeWithText("子ども向けではない").performScrollTo().performClick()
        rule.onNodeWithText("決める").performScrollTo()
        // 選択を保存し終わるまでは押せない。板が閉じる前だと、次の「配信を始める」が板の方に当たる。
        rule.waitUntil(TIMEOUT_MS) { rule.onAllNodes(hasText("決める") and isEnabled()).fetchSemanticsNodes().isNotEmpty() }
        rule.onNodeWithText("決める").performClick()
        rule.waitUntil(TIMEOUT_MS) { rule.onAllNodesWithText("決める").fetchSemanticsNodes().isEmpty() }
        press("配信を始める")
        waitFor("終了")
        val broadcast = app.api!!.broadcasts.values.single()
        assertEquals("朝の散歩", broadcast.title)

        rule.runOnUiThread {
            app.parts.chat!!.receive(ChatEvent.Text("1", System.currentTimeMillis(), ChatAuthor("c1", "視聴者A"), "おはようございます"))
            model.open(Screen.Comments)
        }
        waitFor("おはようございます")
        rule.onNode(hasText("おはようございます", substring = true)).performClick()
        press("配信に固定する")
        assertEquals("1", assertNotNull(app.parts.chat!!.pinned.value).id)
        rule.runOnUiThread { model.back() }

        rule.runOnUiThread { app.parts.publisher!!.lose() }
        waitFor("つなぎ直しています")
        rule.runOnUiThread { app.parts.publisher!!.connected(reconnects = 1) }
        rule.waitUntil(TIMEOUT_MS) { rule.onAllNodesWithText("つなぎ直しています", substring = true).fetchSemanticsNodes().isEmpty() }

        press("終了")
        press("配信を終える")
        waitFor("閉じる")
        assertEquals(BroadcastStatus.COMPLETE, app.api.broadcasts.getValue(broadcast.id).status)
        assertEquals("朝の散歩", app.graph.recaps.recaps.value.single().title)
        press("閉じる")
        waitFor("配信を始める")
    }

    @Test
    fun withOnlyAStreamKey() {
        val (app, _) = launchApp(signIn = false)
        press("配信先を決める")
        rule.onNode(hasSetTextAction()).performTextInput("abcd-efgh-ijkl-1234")
        press("保存する")
        press("配信を始める")
        waitFor("終了")
        assertEquals("abcd-efgh-ijkl-1234", app.parts.publisher!!.target!!.streamKey.value)
        press("終了")
        press("配信を終える")
        waitFor("閉じる")
    }

    private companion object {
        const val TIMEOUT_MS = 10_000L
    }
}
