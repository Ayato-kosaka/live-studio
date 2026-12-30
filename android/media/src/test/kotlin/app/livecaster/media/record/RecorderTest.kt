package app.livecaster.media.record

import app.livecaster.core.Clock
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.media.RecordingConfig
import app.livecaster.media.RecordingFailure
import app.livecaster.media.RecordingState
import app.livecaster.media.audio
import app.livecaster.media.audioFormat
import app.livecaster.media.video
import app.livecaster.media.videoFormat
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

@RunWith(RobolectricTestRunner::class)
class RecorderTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val now = object : Clock {
        @Volatile
        var ms = 1_000L

        override fun monotonicMs() = ms

        override fun epochMs() = 1_800_000_000_000 + ms
    }
    private val states = CopyOnWriteArrayList<RecordingState>()

    @Volatile
    private var free = 10_000_000_000L

    private inner class FakePart(val file: File) : PartWriter {
        val written = ArrayList<String>()
        var finished = false

        init {
            file.writeText("x")
        }

        override fun write(frame: EncodedFrame, ptsUs: Long) {
            gate?.await()
            if (failAfter == totalWrites++) throw IOException("書けない")
            val kind = if (frame.kind == EncodedFrame.Kind.AUDIO) "a" else if (frame.isKeyFrame) "K" else "v"
            written += "$kind${ptsUs / 1_000}"
        }

        override fun finish() {
            if (failFinish) throw IOException("閉じられない")
            finished = true
        }
    }

    private val parts = CopyOnWriteArrayList<FakePart>()

    @Volatile
    private var gate: CountDownLatch? = null
    private var failAfter = -1
    private var totalWrites = 0
    private var failFinish = false

    private fun recorder(splitMs: Long = 10_000) = Recorder(
        RecordingConfig(folder.root, splitEveryMs = splitMs, minFreeBytes = 1_000_000_000),
        now,
        freeBytes = { free },
        writers = { file, _, _ -> FakePart(file).also { parts += it } },
        onState = { states += it },
    )

    private fun Recorder.begin() {
        onVideoFormat(videoFormat())
        onAudioFormat(audioFormat())
    }

    private fun Recorder.end(): RecordingState.Finished {
        stop()
        join()
        return assertIs(states.last())
    }

    @Test
    fun 決めた長さを過ぎた次のキーフレームで分け各ファイルは0から始まる() {
        val r = recorder(splitMs = 3_000)
        r.begin()
        for (ms in 1_000L until 9_000L step 500) {
            r.onFrame(video(ms, key = ms % 2_000 == 0L || ms == 1_000L))
            r.onFrame(audio(ms + 10))
        }
        val done = r.end()
        assertNull(done.failure)
        // 1秒→（4秒で分け）→（8秒で分け）
        assertEquals(3, done.files.size)
        assertTrue(done.files.all { it.exists() && it.extension == "mp4" })
        assertEquals("K0", parts[1].written.first())
        assertEquals("a3510", parts[1].written.last())
        assertTrue(parts.all { it.finished })
        // 1コマも失わない。
        assertEquals(32, parts.sumOf { it.written.size })
        assertTrue(folder.root.listFiles().orEmpty().none { it.name.endsWith(".part") })
    }

    @Test
    fun 解像度が変わったら新しいファイルにする() {
        val r = recorder()
        r.begin()
        r.onFrame(video(0, key = true))
        r.onVideoFormat(videoFormat(720, 1280))
        r.onFrame(audio(20))
        r.onFrame(video(40, key = true))
        assertEquals(2, r.end().files.size)
        assertEquals(listOf("K0"), parts[0].written)
        assertEquals(listOf("K0"), parts[1].written)
    }

    @Test
    fun 書き込みが詰まっても受け取る側は待たず次のキーフレームから続ける() {
        val opened = CountDownLatch(1)
        gate = opened
        val r = recorder()
        r.begin()
        r.onFrame(video(0, key = true))
        val size = (Recorder.MAX_QUEUED_BYTES / 8).toInt()
        val startedNs = System.nanoTime()
        for (i in 1..40) r.onFrame(video(i * 33L, size = size))
        assertTrue(System.nanoTime() - startedNs < 2_000_000_000, "受け取る側を待たせた")
        opened.countDown()
        // 溜まった分が書き終わるまで待ってから、続きを渡す。
        while (parts.firstOrNull()?.written.orEmpty().size < 8) Thread.sleep(5)
        Thread.sleep(50)
        r.onFrame(video(2_000))
        r.onFrame(video(3_000, key = true))
        r.onFrame(video(3_033))
        assertNull(r.end().failure)
        val written = parts.single().written
        assertTrue("v2000" !in written, "キーフレームの無いコマから始めた")
        assertEquals(listOf("K3000", "v3033"), written.takeLast(2))
    }

    @Test
    fun 空き容量が割れたら録画だけを終えそこまでのファイルを残す() {
        val r = recorder()
        r.begin()
        r.onFrame(video(0, key = true))
        r.onFrame(video(33))
        while (parts.firstOrNull()?.written.orEmpty().size < 2) Thread.sleep(5)
        free = 500_000_000
        now.ms += 2_000
        r.onFrame(video(66))
        r.join()
        val done = assertIs<RecordingState.Finished>(states.last())
        assertEquals(RecordingFailure.NO_SPACE, done.failure)
        assertEquals(1, done.files.size)
        // 終わったあとに届いても何も起きない。
        r.onFrame(video(100, key = true))
        r.stop()
    }

    @Test
    fun 書けなくなったら知らせ閉じられないファイルは残さない() {
        failAfter = 1
        failFinish = true
        val r = recorder()
        r.begin()
        r.onFrame(video(0, key = true))
        r.onFrame(video(33))
        r.join()
        val done = assertIs<RecordingState.Finished>(states.last())
        assertEquals(RecordingFailure.WRITE_ERROR, done.failure)
        assertEquals(emptyList(), done.files)
        assertEquals(0, folder.root.listFiles().orEmpty().size)
    }

    @Test
    fun 残り時間は今のビットレートで数える() {
        free = 1_000_000_000 + 6_128_000L / 8 * 3_600
        val r = recorder()
        r.begin()
        r.onFrame(video(0, key = true))
        while (parts.isEmpty()) Thread.sleep(5)
        now.ms += 1_000
        r.onFrame(video(33))
        r.end()
        val on = assertIs<RecordingState.On>(states[states.size - 2])
        assertEquals(3_600, on.remainingSec)
        assertEquals(200, on.bytes)
    }

    @Test
    fun 前に途中で落ちた書きかけは場所を空けるために消す() {
        val broken = File(folder.root, "live-old-01.mp4.part").apply { writeText("x") }
        val finished = File(folder.root, "live-old-02.mp4").apply { writeText("x") }
        recorder().end()
        assertTrue(!broken.exists() && finished.exists())
    }
}
