package app.livecaster

import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.livecaster.core.youtube.Secret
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
import org.junit.rules.TestRule
import org.junit.runner.RunWith
import org.junit.runners.model.Statement

/** 出荷するのと同じ組み立てで、端末が無いと確かめられないところ（起動・作り直し・OS の鍵の置き場）を見る。通信はしない。 */
@RunWith(AndroidJUnit4::class)
class AppOnDeviceTest {
    private val compose = createAndroidComposeRule<MainActivity>()

    /** 画面が開く前に許可しておく。通知の許可は、Android 13 より前には無い。 */
    private val permissions = TestRule { base, _ ->
        object : Statement() {
            override fun evaluate() {
                val instrumentation = InstrumentationRegistry.getInstrumentation()
                val packageName = instrumentation.targetContext.packageName
                buildList {
                    add("android.permission.CAMERA")
                    add("android.permission.RECORD_AUDIO")
                    if (android.os.Build.VERSION.SDK_INT >= 33) add("android.permission.POST_NOTIFICATIONS")
                }.forEach { instrumentation.uiAutomation.grantRuntimePermission(packageName, it) }
                base.evaluate()
            }
        }
    }

    @get:Rule
    val rules: RuleChain = RuleChain.outerRule(permissions).around(compose)

    private val graph get() = (compose.activity.application as LiveCasterApp).graph

    @Before
    @After
    fun forgetTheKey() = runBlocking { graph.keys.clear() }

    private fun waitFor(text: String) =
        compose.waitUntil(10_000) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }

    @Test
    fun savesAStreamKeyAndSurvivesRecreation() {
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
