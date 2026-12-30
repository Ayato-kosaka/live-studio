package app.livecaster

import android.Manifest
import android.app.Application
import android.app.NotificationManager
import android.content.ComponentName
import android.content.pm.ServiceInfo
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.junit4.v2.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.live.LiveService
import app.livecaster.live.Stage
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * 出荷する組み立て（[LiveCasterApp]・本物の部品・本物のマニフェスト）が、入れて最初に開いたときに落ちないか。
 *
 * JVM にはカメラ・GPU・Keystore が無いので、映るところまでは見られない。それは端末の試験（AppOnDeviceTest ほか）で見る。
 */
@RunWith(AndroidJUnit4::class)
@Config(qualifiers = "ja-w360dp-h740dp-xhdpi")
class LaunchTest {
    @get:Rule
    val compose = createEmptyComposeRule()

    private val app get() = ApplicationProvider.getApplicationContext<Application>() as LiveCasterApp

    private fun waitFor(text: String) =
        compose.waitUntil(20_000) { compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }

    /** 最初に開いたときの同意。 */
    private fun agree() {
        waitFor("同意して始める")
        compose.onNodeWithText("同意して始める").performClick()
    }

    private fun grant() = shadowOf(app).grantPermissions(
        Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS,
    )

    @Test
    fun opensWithoutPermissions() {
        ActivityScenario.launch(MainActivity::class.java).use {
            agree()
            waitFor("許可")
            it.moveToState(Lifecycle.State.CREATED)
            it.moveToState(Lifecycle.State.RESUMED)
            it.recreate()
            waitFor("許可")
        }
    }

    @Test
    fun opensWithPermissionsAndSurvivesABrokenCamera() {
        grant()
        ActivityScenario.launch(MainActivity::class.java).use {
            agree()
            waitFor("配信先を決める")
            compose.onNodeWithText("配信先を決める").performClick()
            // ログインを入れた版は、ログインの側から開く。
            if (BuildConfig.GOOGLE_SIGN_IN) {
                waitFor("Google でログイン")
                compose.onNodeWithText("配信キー").performClick()
            }
            waitFor("保存する")
            compose.onNode(hasSetTextAction()).performTextInput("abcd-efgh-ijkl-1234")
            it.recreate()
            assertEquals(Lifecycle.State.RESUMED, it.state)
            assertEquals(Stage.PREPARING, app.graph.controller.status.value.stage)
        }
    }

    @Test
    fun theServiceOfTheManifestStartsInTheForegroundWithCameraAndMicrophone() {
        grant()
        LiveService.start(app)
        val service = Robolectric.buildService(LiveService::class.java, shadowOf(app).nextStartedService)
            .create().startCommand(0, 1).get()
        val shadow = shadowOf(service)
        assertTrue(shadow.lastForegroundNotificationId != 0)
        val declared = app.packageManager.getServiceInfo(ComponentName(app, LiveService::class.java), 0).foregroundServiceType
        val cameraAndMicrophone = ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
        assertEquals(cameraAndMicrophone or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION, declared)
        // 画面を写す種類は、利用者が同意してからでないと、始めるときに OS に断られる。
        assertEquals(cameraAndMicrophone, service.foregroundServiceType)
        val channel = app.getSystemService(NotificationManager::class.java).getNotificationChannel(shadow.lastForegroundNotification.channelId)
        assertNotNull(channel)
    }
}
