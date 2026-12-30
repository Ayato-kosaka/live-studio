package app.livecaster.media.overlay

import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Reaction
import app.livecaster.core.scene.ReactionKind
import app.livecaster.core.scene.TextMotion
import app.livecaster.media.gl.ContentRect
import app.livecaster.media.gl.Geometry
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class MotionTest {
    private val frame = Frame(0.1f, 0.4f, 0.8f, 0.1f)

    @Test
    fun 流す文字は右から入って左へ出きり枠の外には描かない() {
        // 枠の2倍の長さの文字。
        val content = ContentRect(0f, 0.2f, 2f, 0.6f)
        fun at(ms: Long) = TextMotions.look(TextMotion.SCROLL, frame, content, speed = 1f, nowMs = ms)
        assertNull(at(0))
        val entering = assertNotNull(at(250)).content
        assertEquals(0.75f, entering.x, 1e-3f)
        assertEquals(0.25f, entering.width, 1e-3f)
        val middle = assertNotNull(at(1_500))
        assertEquals(ContentRect(0f, 0.2f, 1f, 0.6f), middle.content)
        // 絵の 0.25〜0.75 が枠いっぱいに出る（左の端は、もう出ていった）。
        assertEquals(0.25f, Geometry.map(middle.textureMatrix, 0f, 0.5f).first, 1e-3f)
        assertEquals(0.75f, Geometry.map(middle.textureMatrix, 1f, 0.5f).first, 1e-3f)
        assertEquals(0.1f, assertNotNull(at(2_900)).content.width, 1e-3f)
        assertEquals(at(250)?.content, at(3_250)?.content)
    }

    @Test
    fun 明滅と揺れは読めなくなるほど動かない() {
        for (ms in 0L..5_000L step 50) {
            val pulse = assertNotNull(TextMotions.look(TextMotion.PULSE, frame, ContentRect.FULL, 1f, ms))
            assertTrue(pulse.opacity in 0.29f..1.0001f)
            val bounce = assertNotNull(TextMotions.look(TextMotion.BOUNCE, frame, ContentRect.FULL, 1f, ms))
            assertEquals(frame.y, bounce.frame.y, 0.01f)
        }
    }

    @Test
    fun 感情の効果は全種類が出て数秒で消える() {
        for (kind in ReactionKind.entries) {
            val stage = ReactionStage()
            stage.update(Reaction(1, kind), allowed = true, nowMs = 1_000)
            assertTrue(stage.look(1_800).single().second.isNotEmpty(), "$kind")
            for (ms in 1_000L until 1_000 + ReactionStage.DURATION_MS step 33) {
                for (p in stage.look(ms).flatMap { it.second }) {
                    assertTrue(p.opacity in 0f..1f && p.size > 0f && p.x.isFinite() && p.y.isFinite(), "$kind $p")
                }
            }
            assertTrue(stage.look(1_000 + ReactionStage.DURATION_MS).isEmpty())
            // 同じ知らせが何度渡っても、もう一度は出さない。
            stage.update(Reaction(1, kind), allowed = true, nowMs = 9_000)
            assertTrue(stage.look(9_100).isEmpty())
        }
    }

    @Test
    fun 連打しても重なりは決めた数までで熱で止めたら残さない() {
        val stage = ReactionStage()
        repeat(20) { stage.update(Reaction(it.toLong(), ReactionKind.LOVE), allowed = true, nowMs = 100L + it) }
        assertEquals(ReactionStage.MAX_AT_ONCE, stage.look(500).size)
        stage.update(Reaction(19, ReactionKind.LOVE), allowed = false, nowMs = 600)
        assertTrue(stage.look(601).isEmpty())
        stage.update(Reaction(20, ReactionKind.LOVE), allowed = false, nowMs = 700)
        stage.update(Reaction(20, ReactionKind.LOVE), allowed = true, nowMs = 800)
        assertTrue(stage.look(900).isEmpty(), "止めているあいだに押したものを、あとから出さない")
    }

    private fun comment(id: Int) = ChatEvent.Text("c$id", 0, ChatAuthor("u", "名前"), "こんにちは $id")

    @Test
    fun 毎秒500件届いても替えるのは毎秒4回まで() {
        val flow = CommentFlow()
        var changes = 0
        var last = emptyList<ChatEvent>()
        for (ms in 0L until 10_000 step 33) {
            val newest = (ms / 2).toInt()
            val now = flow.visible(List(10) { comment(newest + it) }, 5, null, ms)
            if (now != last) changes++
            last = now
            assertTrue(now.size <= 5)
        }
        assertTrue(changes in 30..40, "$changes 回")
    }

    @Test
    fun 消されたコメントはすぐ消え_古いものは決めた長さで消える() {
        val flow = CommentFlow()
        val (a, b, c) = List(3) { comment(it) }
        assertEquals(listOf(a, b), flow.visible(listOf(a, b), 5, 5_000, 0))
        assertEquals(listOf(b, c), flow.visible(listOf(b, c), 5, 5_000, 1_000))
        assertEquals(listOf(c), flow.visible(listOf(b, c), 5, 5_000, 5_000))
        assertTrue(flow.visible(listOf(b, c), 5, 5_000, 6_000).isEmpty())
        assertTrue(flow.visible(emptyList(), 5, 5_000, 7_000).isEmpty())
    }

    @Test
    fun 固定したコメントは決めた長さで消え_替えたら数え直す() {
        val pins = PinTimeline()
        pins.update(comment(1), 1_000)
        pins.update(comment(1), 4_000)
        assertTrue(pins.isShown(5_000, 5_999))
        assertTrue(!pins.isShown(5_000, 6_000))
        assertTrue(pins.isShown(null, 1_000_000))
        pins.update(comment(2), 7_000)
        assertTrue(pins.isShown(5_000, 11_999))
    }
}
