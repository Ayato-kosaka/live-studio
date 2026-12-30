package app.livecaster.stand

import androidx.compose.ui.test.ComposeTimeoutException
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isEnabled
import androidx.compose.ui.test.junit4.ComposeTestRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import app.livecaster.AppGraph
import app.livecaster.core.chat.ChatConnection
import app.livecaster.core.scene.Layer
import java.io.ByteArrayOutputStream
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * 仕様7章の E2E の道を、画面を押すだけでたどる。相手は、擬似 YouTube と本物の RTMP 受信サーバー。
 * 起動 → 設定 → 配信開始 → コメント → 固定 → 回線断と復帰 → 終了 → まとめ → 書き出した JSON と、受けた映像の検査。
 *
 * 画面の下は、JVM では映像だけが素材の再生で、端末では全部がアプリの本物。
 */
class StandFlow(
    private val rule: ComposeTestRule,
    private val graph: AppGraph,
    private val stand: StandClient,
    /** 待つ長さを何倍にするか。KVM の無い機械のエミュレーターで使う。 */
    private val pace: Int = 1,
) {
    /** [size] は、受けた映像にあるはずの大きさ（例 `480x848`）。[firstRun] は、まだ規約に同意していないとき。 */
    fun run(size: String, firstRun: Boolean = false) {
        if (firstRun) press("同意して始める")
        startWithANewBroadcast()
        readAndPinAComment()
        loseAndRecoverTheLine()
        endAndCheckTheRecap(size)
    }

    private var startedNs = 0L

    private fun startWithANewBroadcast() {
        press("配信先を決める")
        waitFor("決める")
        rule.onNode(hasSetTextAction()).performTextInput(TITLE)
        rule.onNodeWithText("子ども向けではない").performScrollTo().performClick()
        rule.onNodeWithText("決める").performScrollTo()
        press("決める")
        // 板の「決める」は「配信を始める」の真上に重なる。閉じる前に押すと、板の方を押してしまう。
        waitUntil("板が閉じる") { rule.onAllNodesWithText("決める").fetchSemanticsNodes().isEmpty() }
        startedNs = System.nanoTime()
        press("配信を始める")
        waitFor("終了")
        waitUntil("映像が届いて、配信枠が始まる") { stand.state().let { it.receiving && it.broadcasts == listOf("live") } }
        // アプリが配信枠を見に行き、コメントの部屋を開くまで。
        waitUntil("コメントを読み始める") { graph.parts.chat!!.state.value.connection == ChatConnection.LIVE }
    }

    private fun readAndPinAComment() {
        stand.comment("視聴者A", COMMENT)
        stand.support("視聴者B", "応援しています")
        waitFor(COMMENT)
        press("ほか")
        press("コメント")
        waitFor("応援しています")
        rule.onNode(hasText(COMMENT, substring = true)).performClick()
        press("配信に固定する")
        waitUntil("固定した中身が映像の側に渡る") { graph.parts.chat!!.pinned.value != null }
        assertTrue(graph.scenes.collection.value.active.layers.any { it is Layer.PinnedComment })
        rule.onNodeWithContentDescription("戻る").performClick()
        waitFor("終了")
    }

    private fun loseAndRecoverTheLine() {
        sendForAWhile()
        stand.down()
        waitFor("つなぎ直しています")
        waitUntil("相手からも、切れて見える") { !stand.state().receiving }
        assertEquals(listOf("live"), stand.state().broadcasts, "回線が切れても、配信枠は終わらない")
        // 切れているあいだもコメントは届く。
        stand.comment("視聴者C", "映像が止まった")
        waitFor("映像が止まった")
        stand.up()
        waitUntil("つなぎ直して、同じ枠に届く") { stand.state().let { it.receiving && it.broadcasts == listOf("live") } }
        waitUntil("つなぎ直しの表示が消える") { !shown("つなぎ直しています") }
        sendForAWhile()
    }

    /** 受けた側で映像を調べられるだけの長さを送る。ffmpeg は、最初の数秒を読んでから書き始める。 */
    private fun sendForAWhile() {
        val until = System.nanoTime() + 6_000_000_000 * pace
        waitUntil("映像を送る") { System.nanoTime() > until }
    }

    private fun endAndCheckTheRecap(size: String) {
        press("終了")
        press("配信を終える")
        val spentMs = (System.nanoTime() - startedNs) / 1_000_000
        waitFor("配信のまとめ")
        waitFor(TITLE)
        assertEquals(listOf("complete"), stand.state().broadcasts)

        val recap = graph.recaps.recaps.value.single()
        assertEquals(TITLE, recap.title)
        assertNull(recap.leftOpenBroadcastId)
        assertTrue(recap.summary.disconnects >= 1)
        assertEquals(3, recap.summary.chatReceived)

        val exported = runBlocking { ByteArrayOutputStream().also { graph.parts.sessionLogs.export(recap.id, it) }.toString("UTF-8") }
        val json = Json.parseToJsonElement(exported).jsonObject
        assertTrue(json.isNotEmpty())
        for (secret in listOf(stand.state().accessToken, "fake-key-", COMMENT, "視聴者A")) assertTrue(secret !in exported, "書き出しに $secret が入っている")

        checkTheVideo(stand.report(), size, spentMs)
        press("閉じる")
        waitFor("配信を始める")
    }

    private fun checkTheVideo(report: JsonObject, size: String, spentMs: Long) {
        val parts = report.getValue("parts").jsonArray.map { it.jsonObject }
        assertTrue(parts.size >= 2, "切れる前と後で、2回つながる: $report")
        parts.forEach { part ->
            fun number(name: String) = part.getValue(name).jsonPrimitive.int
            val streams = part.getValue("streams").jsonArray.map { it.jsonPrimitive.content }
            assertEquals(2, streams.size, "$part")
            assertTrue("h264|${size.replace('x', '|')}" in streams && streams.any { it.startsWith("aac|48000|") }, "$part")
            assertTrue(number("videoFrames") > 0 && number("audioFrames") > 0, "$part")
            assertTrue(part.getValue("startsWithKeyFrame").jsonPrimitive.boolean, "$part")
            assertTrue(part.getValue("timesMoveForward").jsonPrimitive.boolean, "$part")
            assertEquals("", part.getValue("decodeErrors").jsonPrimitive.content)
        }
        val last = parts.map { it.getValue("lastMs").jsonPrimitive.int }
        val first = parts.map { it.getValue("firstMs").jsonPrimitive.int }
        assertTrue(first.drop(1).zip(last).all { (next, before) -> next > before }, "つなぎ直しても、時刻は戻らない: $report")
        // 時刻が前へ進むだけでは、実際より速く進んでいても気付けない。
        assertTrue(last.last() - first.first() < spentMs + CLOCK_SLACK_MS, "$spentMs ミリ秒の配信より、受けた時刻が先へ行かない: $report")
        assertNotNull(report["unitsUsed"])
    }

    private fun shown(text: String) = rule.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty()

    private fun waitFor(text: String) = waitUntil("「$text」が出る") { shown(text) }

    /** 押せるようになってから押す。直前の選択を保存し終わるまで、押せないボタンがある。 */
    private fun press(text: String) {
        val button = hasText(text) and isEnabled()
        waitUntil("「$text」が押せる") { rule.onAllNodes(button).fetchSemanticsNodes().isNotEmpty() }
        rule.onAllNodes(button).onFirst().performClick()
        rule.waitForIdle()
    }

    private fun waitUntil(what: String, condition: () -> Boolean) = try {
        rule.waitUntil(TIMEOUT_MS * pace, condition)
    } catch (e: ComposeTimeoutException) {
        throw AssertionError("待っても来ない: $what（いま ${graph.controller.status.value}）", e)
    }

    private companion object {
        /** エミュレーターは遅い。 */
        const val TIMEOUT_MS = 60_000L
        const val CLOCK_SLACK_MS = 2_000L
        const val TITLE = "朝の散歩"
        const val COMMENT = "おはようございます"
    }
}
