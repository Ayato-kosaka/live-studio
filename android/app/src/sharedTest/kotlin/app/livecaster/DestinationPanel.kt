package app.livecaster

import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isEnabled
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.junit4.ComposeTestRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput

/**
 * 「配信先」の板を埋めて閉じる。
 *
 * 題を入れると、端末ではキーボードが遅れてせり上がり、その途中で押すとボタンが動いて外れる。題は最後に入れ、
 * 板が閉じなければ、人と同じに、見える所まで送って押し直す。
 */
internal fun ComposeTestRule.decideDestination(title: String, waitUntil: (String, () -> Boolean) -> Unit) {
    val notForKids = hasText("子ども向けではない")
    onNode(notForKids).performScrollTo().performClick()
    // 選択を保存し終わるまでは「決める」を押せない。
    waitUntil("子ども向けかどうかが選ばれる") { onAllNodes(notForKids and isSelected()).fetchSemanticsNodes().isNotEmpty() }
    onNode(hasSetTextAction()).performTextInput(title)
    waitUntil("「決める」が押せる") { onAllNodes(hasText("決める") and isEnabled()).fetchSemanticsNodes().isNotEmpty() }
    // 板の「決める」は「配信を始める」の真上に重なる。閉じる前に先へ進むと、板の方を押してしまう。
    waitUntil("板が閉じる") {
        val open = { onAllNodesWithText("決める").fetchSemanticsNodes().isNotEmpty() }
        if (open()) onNodeWithText("決める").performScrollTo().performClick()
        waitForIdle()
        !open()
    }
}
