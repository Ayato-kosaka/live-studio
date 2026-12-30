package app.livecaster.stand

import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.AllPermissions
import app.livecaster.LiveCasterApp
import app.livecaster.MainActivity
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain
import org.junit.runner.RunWith

/**
 * 端末の中の通しの試験。カメラとマイクの代わりに生成した絵と音を、本物の GL・MediaCodec・送信で送る。
 * 相手（`tools/stand`）は端末の外で動かす。相手の場所を渡さない実行では飛ばし、渡したのに届かなければ失敗する。
 */
@RunWith(AndroidJUnit4::class)
class StandOnDeviceTest {
    private val compose = createAndroidComposeRule<MainActivity>()

    @get:Rule
    val rules: RuleChain = RuleChain.outerRule(AllPermissions).around(compose)

    @Test
    fun theWholeWay() {
        val url = standUrl()
        assumeTrue("E2E の相手（stand）を渡していない", url != null)
        val graph = (compose.activity.application as LiveCasterApp).graph
        StandFlow(compose, graph, StandClient(url!!), pace, lingerMs()).run("480x848")
    }
}
