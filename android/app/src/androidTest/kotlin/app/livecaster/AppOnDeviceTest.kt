package app.livecaster

import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.core.youtube.Secret
import app.livecaster.stand.pace
import app.livecaster.store.AndroidKeystoreKey
import app.livecaster.store.StreamKeyStore
import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.runner.RunWith

/** 出荷するのと同じ組み立てで、端末が無いと確かめられないところ（起動・作り直し・OS の鍵の置き場）を見る。通信はしない。 */
@RunWith(AndroidJUnit4::class)
class AppOnDeviceTest {
    private val compose = createAndroidComposeRule<MainActivity>()

    @get:Rule
    val rules: RuleChain = RuleChain.outerRule(AllPermissions).around(compose)

    private val graph get() = (compose.activity.application as LiveCasterApp).graph

    @Before
    @After
    fun forgetTheKey() = runBlocking<Unit> { graph.keys.clear() }

    private fun waitFor(text: String) =
        compose.waitUntil(10_000L * pace) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }

    @Test
    fun savesAStreamKeyAndSurvivesRecreation() {
        // 規約への同意は、前の試験で済んでいることもある。
        compose.waitUntil(10_000L * pace) { listOf("同意して始める", "配信先を決める").any { compose.onAllNodesWithText(it).fetchSemanticsNodes().isNotEmpty() } }
        compose.onAllNodesWithText("同意して始める").fetchSemanticsNodes().firstOrNull()?.let { compose.onNodeWithText("同意して始める").performClick() }
        waitFor("配信先を決める")
        compose.onNodeWithText("配信先を決める").performClick()
        compose.onNode(hasSetTextAction()).performTextInput(KEY)
        compose.onNodeWithText("保存する").performClick()
        waitFor("配信を始める")
        compose.activityRule.scenario.recreate()
        waitFor("配信を始める")
        assertEquals(KEY, runBlocking { graph.keys.load() }?.value)
    }

    @Test
    fun theKeyIsNotReadableOnTheDisk(): Unit = runBlocking {
        val file = File(graph.context.noBackupFilesDir, "stream-key-test")
        try {
            StreamKeyStore(file, AndroidKeystoreKey("stream-key-test")).save(Secret(KEY))
            assertFalse(KEY in file.readBytes().decodeToString())
            assertEquals(KEY, StreamKeyStore(file, AndroidKeystoreKey("stream-key-test")).load()?.value)
        } finally {
            file.delete()
        }
    }

    private companion object {
        const val KEY = "abcd-efgh-ijkl-1234"
    }
}
