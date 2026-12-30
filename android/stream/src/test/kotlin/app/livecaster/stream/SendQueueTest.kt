package app.livecaster.stream

import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrame.Kind
import kotlinx.coroutines.test.runTest
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

class SendQueueTest {
    private val queue = SendQueue().apply {
        setVideoFormat(videoFormat())
        setAudioFormat(audioFormat())
        reset()
        resume()
    }

    private suspend fun drain(): List<EncodedFrame> {
        queue.close()
        return buildList {
            while (true) {
                add((queue.take() ?: break).frame)
                queue.sent()
            }
        }
    }

    private fun List<EncodedFrame>.ms(kind: Kind) = filter { it.kind == kind }.map { it.ptsUs / 1_000 }

    /** 30fps・キーフレーム [gopMs] ごとの映像と、20ミリ秒ごとの音を、時刻の順に入れる。頼まれた回数を返す。 */
    private fun fill(untilMs: Long, gopMs: Long, fromMs: Long = 0): Int {
        var asked = 0
        for (ms in fromMs until untilMs) {
            if (ms % 40 == 0L && queue.offer(videoFrame(ms, key = ms % gopMs == 0L))) asked++
            if (ms % 20 == 0L) queue.offer(audioFrame(ms))
        }
        return asked
    }

    @Test
    fun つないだら最初に出るのはキーフレームで_それより前の音と映像は入れない() = runTest {
        queue.offer(audioFrame(0))
        queue.offer(videoFrame(10))
        assertTrue(queue.needsKeyFrame)
        queue.offer(videoFrame(40, key = true))
        assertFalse(queue.needsKeyFrame)
        queue.offer(audioFrame(45))
        assertEquals(listOf(40L, 45L), drain().map { it.ptsUs / 1_000 })
        assertEquals(0, queue.droppedVideo, "始まる前に手放した分は、失ったと数えない")
        assertEquals(0, queue.droppedAudio)
    }

    @Test
    fun 長くなったら先頭から次のキーフレームの手前までだけを捨て_音は残す() = runTest {
        assertEquals(0, fill(untilMs = 3_100, gopMs = 1_000))
        val sent = drain()
        val video = sent.filter { it.kind == Kind.VIDEO }
        assertTrue(video.first().isKeyFrame)
        assertEquals(1_000, video.first().ptsUs / 1_000)
        assertEquals((1_000L until 3_100 step 40).toList(), sent.ms(Kind.VIDEO))
        assertEquals((0L until 3_100 step 20).toList(), sent.ms(Kind.AUDIO))
        assertEquals(25, queue.droppedVideo)
        assertEquals(0, queue.droppedAudio)
    }

    @Test
    fun 送りかけの絵の続きも_次のキーフレームの手前まで捨てる() = runTest {
        fill(untilMs = 500, gopMs = 1_000)
        repeat(10) {
            queue.take()
            queue.sent()
        }
        fill(untilMs = 3_400, gopMs = 1_000, fromMs = 500)
        val video = drain().filter { it.kind == Kind.VIDEO }
        assertTrue(video.first().isKeyFrame)
    }

    @Test
    fun 待っている中にキーフレームが無ければ_頼むのは1回だけで_来るまで絵を残す() = runTest {
        assertEquals(1, fill(untilMs = 5_000, gopMs = 100_000))
        assertEquals(0, queue.droppedVideo)
        assertTrue(queue.needsKeyFrame)
        queue.offer(videoFrame(5_000, key = true))
        assertFalse(queue.needsKeyFrame)
        assertEquals(125, queue.droppedVideo)
        assertEquals(listOf(5_000L), drain().ms(Kind.VIDEO))
    }

    @Test
    fun 頼んだキーフレームが来なければ全部捨て_次のキーフレームまで入れない() = runTest {
        fill(untilMs = 7_000, gopMs = 100_000)
        assertEquals(175, queue.droppedVideo)
        assertTrue(queue.needsKeyFrame)
        queue.offer(videoFrame(7_000, key = true))
        val sent = drain()
        assertEquals(listOf(7_000L), sent.ms(Kind.VIDEO))
        assertEquals(350, sent.ms(Kind.AUDIO).size)
    }

    @Test
    fun 大きな絵が続いてもメモリの上限を守る() {
        for (i in 0L until 100) queue.offer(videoFrame(i, key = i == 0L, size = 1_000_000))
        assertTrue(queue.size().bytes <= 16_000_000 + 1_000_100)
    }

    @Test
    fun 切れているあいだは溜めない_音を手放した分は不具合に数えない() = runTest {
        fill(untilMs = 1_000, gopMs = 1_000)
        queue.pause()
        assertEquals(SendQueue.Size(0, 0), queue.size())
        fill(untilMs = 60_000, gopMs = 1_000, fromMs = 1_000)
        assertEquals(SendQueue.Size(0, 0), queue.size())
        assertEquals(1_500, queue.droppedVideo)
        assertEquals(0, queue.droppedAudio)
        queue.resume()
        fill(untilMs = 61_500, gopMs = 1_000, fromMs = 60_500)
        val sent = drain()
        assertEquals(61_000, sent.first().ptsUs / 1_000)
        assertTrue(sent.first().isKeyFrame)
    }

    @Test
    fun 形が変わったら_列の途中でもそれぞれの形を添えて出す() = runTest {
        val old = videoFormat()
        val new = videoFormat(1280, 720)
        queue.setVideoFormat(old)
        queue.offer(videoFrame(0, key = true))
        queue.setVideoFormat(new)
        queue.offer(videoFrame(40))
        queue.offer(videoFrame(80, key = true))
        assertSame(old, queue.take()!!.video)
        val second = queue.take()!!
        assertSame(new, second.video)
        assertTrue(second.frame.isKeyFrame, "新しい形で復号できない絵は入れない")
    }

    @Test
    fun 開始符号の無い壊れた絵は_次のキーフレームまで捨てる() = runTest {
        queue.offer(videoFrame(0, key = true))
        assertTrue(queue.offer(EncodedFrame(Kind.VIDEO, byteArrayOf(9, 9, 9, 9, 9), 40_000, isKeyFrame = false)))
        queue.offer(videoFrame(80))
        queue.offer(videoFrame(120, key = true))
        assertEquals(listOf(0L, 120L), drain().ms(Kind.VIDEO))
        assertEquals(2, queue.droppedVideo)
    }

    @Test
    fun 送信待ちは_送っている途中のものから新しいものまでを数える() = runTest {
        queue.offer(videoFrame(0, key = true))
        queue.offer(audioFrame(20))
        queue.offer(audioFrame(500))
        assertEquals(500, queue.size().ms)
        queue.take()
        assertEquals(500, queue.size().ms)
        queue.sent()
        assertEquals(SendQueue.Size(480, 40), queue.size())
    }

    @Test
    fun 終わりの後は受け取らず_出し切ったら終わる() = runTest {
        queue.offer(videoFrame(0, key = true))
        queue.close()
        queue.offer(audioFrame(20))
        assertEquals(0, queue.take()!!.frame.ptsUs)
        assertNull(queue.take())
    }
}
