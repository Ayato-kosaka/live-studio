package app.livecaster

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** 仕様7章の E2E の最初の段（起動）。設定から先の段は、画面ができたら同じ場所に足す。 */
@RunWith(AndroidJUnit4::class)
class LaunchE2eTest {
    @get:Rule
    val rule = createAndroidComposeRule<MainActivity>()

    @Test
    fun launchesAndSurvivesRecreation() {
        rule.onNodeWithText("配信の準備").assertIsDisplayed()
        rule.activityRule.scenario.recreate()
        rule.onNodeWithText("配信の準備").assertIsDisplayed()
    }
}
