package app.livecaster.media.audio

import android.net.Uri
import app.livecaster.core.scene.FeedSource
import app.livecaster.media.input.FeedAudio
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.random.Random
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class AudioTest {
    private fun sine(frames: Int, hz: Double, level: Float, rate: Int = AudioSpec.SAMPLE_RATE, from: Int = 0) =
        FloatArray(frames) { (sin(2 * PI * hz * (it + from) / rate) * level).toFloat() }

    private fun rms(pcm: ShortArray) = sqrt(pcm.sumOf { (it / 32_768.0) * (it / 32_768.0) } / pcm.size)

    /** [blocks] 回混ぜ、最後のブロックの大きさを返す。 */
    private fun run(
        mixer: AudioMixer,
        blocks: Int,
        mic: Float = 0f,
        bgm: Float = 0f,
        alert: Float = 0f,
        micTarget: Float = 1f,
        bgmTarget: Float = 0f,
        duck: Boolean = false,
    ): Double {
        val block = AudioMixer.Block()
        repeat(blocks) { n ->
            sine(AudioSpec.BLOCK, 200.0, mic, from = n * AudioSpec.BLOCK).copyInto(block.mic)
            val b = sine(AudioSpec.BLOCK, 1_000.0, bgm, from = n * AudioSpec.BLOCK)
            val a = sine(AudioSpec.BLOCK, 3_000.0, alert, from = n * AudioSpec.BLOCK)
            for (i in b.indices) for (c in 0..1) {
                block.bgm[i * 2 + c] = b[i]
                block.alert[i * 2 + c] = a[i]
            }
            mixer.mix(block, micTarget, bgmTarget, duck)
        }
        return rms(block.out)
    }

    @Test
    fun 消音はマイクだけを消しBGMと通知は残す() {
        val quiet = AudioMixer()
        assertTrue(run(quiet, 20, mic = 0.5f, micTarget = 0f) < 1e-4)
        assertEquals(0f, quiet.micPeak)
        assertTrue(run(AudioMixer(), 40, mic = 0.5f, micTarget = 0f, bgm = 0.5f, bgmTarget = 0.5f) > 0.1)
        assertTrue(run(AudioMixer(), 20, mic = 0.5f, micTarget = 0f, alert = 0.5f) > 0.3)
    }

    @Test
    fun 声が入るとBGMが下がり黙ると戻る() {
        val mixer = AudioMixer()
        val before = run(mixer, 60, bgm = 0.5f, bgmTarget = 0.5f, duck = true)
        run(mixer, 20, mic = 0.3f, bgm = 0.5f, bgmTarget = 0.5f, duck = true)
        // 話し終わった直後。声そのものは入っていないので、BGM の大きさだけが見える。
        val during = run(mixer, 1, bgm = 0.5f, bgmTarget = 0.5f, duck = true)
        val after = run(mixer, 150, bgm = 0.5f, bgmTarget = 0.5f, duck = true)
        assertTrue(during < before * 0.3, "$before → $during")
        assertTrue(after > before * 0.95, "$before → $after")
    }

    @Test
    fun 外からの音は_それぞれの音量で足し_つないだ直後は小さく始まる() {
        val feeds = mapOf(
            FeedSource.EXTERNAL_CAMERA to FeedAudio { it.fill(0.4f) },
            FeedSource.SCREEN to FeedAudio { it.fill(0.2f) },
        )
        val mixer = FeedMixer()
        val out = FloatArray(AudioSpec.BLOCK * 2)
        val volumes = mapOf(FeedSource.SCREEN to 0.5f)
        mixer.read(feeds, volumes, out)
        assertTrue(abs(out.first()) < 0.01f)
        repeat(3) { mixer.read(feeds, volumes, out) }
        assertEquals(0.4f + 0.1f, out.last(), 1e-4f)
        mixer.read(emptyMap(), volumes, out)
        assertTrue(out.all { it == 0f })

        val block = AudioMixer.Block()
        block.feed.fill(0.25f)
        AudioMixer().mix(block, micTarget = 0f, bgmTarget = 0f, duck = false)
        assertEquals(0.25f, block.out.last() / 32_767f, 1e-3f)
    }

    @Test
    fun 下げる設定を切っていれば声が入ってもBGMは変わらない() {
        val mixer = AudioMixer()
        run(mixer, 60, mic = 0.3f, bgm = 0.5f, bgmTarget = 0.5f)
        val during = run(mixer, 1, bgm = 0.5f, bgmTarget = 0.5f)
        assertEquals(0.5 * 0.5 / sqrt(2.0), during, 0.01)
    }

    @Test
    fun 雑踏の中でも騒がしさに慣れて声だけを見分ける() {
        val random = Random(2)
        val detector = SpeechDetector()
        fun noise() = FloatArray(AudioSpec.BLOCK) { random.nextFloat() * 0.06f - 0.03f }
        // 静かな所から雑踏へ。約30秒で慣れる。
        repeat(1_400) { detector.accept(noise()) }
        assertFalse(detector.accept(noise()))
        val voice = noise().also { n -> sine(AudioSpec.BLOCK, 180.0, 0.3f).forEachIndexed { i, v -> n[i] += v } }
        assertTrue(detector.accept(voice))
    }

    @Test
    fun 大きな音が重なっても割れず超えない() {
        assertEquals(0.5f, AudioMixer.limit(0.5f))
        var last = 0f
        for (i in 0..400) {
            val v = AudioMixer.limit(i / 100f)
            assertTrue(v >= last && v < 1f, "$i: $v")
            last = v
        }
        assertEquals(-AudioMixer.limit(2f), AudioMixer.limit(-2f))
        assertTrue(run(AudioMixer(), 40, mic = 0.9f, micTarget = 4f, bgm = 0.9f, bgmTarget = 1f, alert = 0.9f) <= 1.0)
    }

    @Test
    fun 音量を変えた瞬間に音が飛ばない() {
        val gain = SmoothGain(1f)
        var before = 1f
        repeat(AudioSpec.SAMPLE_RATE / 50 + 1) {
            val now = gain.next(0f)
            assertTrue(abs(now - before) < 0.002f)
            before = now
        }
        assertEquals(0f, before)
    }

    @Test
    fun どんな塊で渡しても同じ48kHzの音になる() {
        for ((rate, channels) in listOf(44_100 to 2, 48_000 to 1, 22_050 to 1, 96_000 to 2)) {
            val seconds = 2
            val mono = sine(rate * seconds, 440.0, 0.5f, rate)
            val input = FloatArray(mono.size * channels) { mono[it / channels] }
            val random = Random(rate)
            val resampler = Resampler(rate, channels)
            val out = ArrayList<Float>()
            var at = 0
            while (at < mono.size) {
                val n = minOf(random.nextInt(1, 3_000), mono.size - at)
                resampler.process(input.copyOfRange(at * channels, (at + n) * channels), n).forEach(out::add)
                at += n
            }
            val frames = out.size / 2
            assertTrue(abs(frames - 48_000 * seconds) <= 4, "$rate: $frames")
            // 出だしのずれ（1フレーム以内）を除いて、同じ 440Hz の波になっている。
            var worst = 0f
            for (i in 100 until frames - 100) {
                worst = max(worst, abs(out[i * 2] - (sin(2 * PI * 440 * i / 48_000) * 0.5).toFloat()))
                assertEquals(out[i * 2], out[i * 2 + 1])
            }
            assertTrue(worst < 0.04f, "$rate: ずれ $worst")
        }
    }

    @Test
    fun 曲の待ち行列は順番を保ち足りない分は無音にし閉じれば書く側が止まる() {
        val ring = PcmRing(100)
        val source = FloatArray(500 * 2) { (it / 2 + 1).toFloat() }
        var result = true
        val writer = thread { result = ring.write(source, 500) }
        val got = ArrayList<Float>()
        while (got.size < 300) {
            val into = FloatArray(60)
            val n = ring.read(into)
            for (i in 0 until n) got += into[i * 2]
            if (n < 30) assertEquals(0f, into[59])
        }
        assertContentEquals(FloatArray(got.size) { it + 1f }.toList(), got)
        ring.close()
        writer.join(5_000)
        assertFalse(writer.isAlive)
        assertFalse(result)
    }

    private val block = AudioSpec.BLOCK_NS

    @Test
    fun マイクの刻みが端末の時計とずれていても24時間で音がずれない() {
        val clock = AudioPtsClock()
        // マイクが 100ppm 速い（安いマイクの悪い方）。
        var pts = 0L
        var measured = 0L
        val random = Random(7)
        repeat(4_000_000) { i ->
            measured = (i * block * 0.9999).toLong()
            val slot = clock.place(measured + random.nextLong(-3_000_000, 3_000_000))
            assertTrue(slot.ptsNs > pts || i == 0)
            assertFalse(slot.drop)
            assertEquals(0, slot.silenceBlocks)
            pts = slot.ptsNs
        }
        assertTrue(measured > 23 * 3_600_000_000_000)
        assertTrue(abs(pts - measured) < 10_000_000, "${(pts - measured) / 1e6} ミリ秒")
    }

    @Test
    fun マイクを取り上げられて空いた時間は無音で埋め古い音は捨てる() {
        val clock = AudioPtsClock()
        assertEquals(AudioPtsClock.Slot(0), clock.place(0))
        val slot = clock.place(block + 1_000_000_000)
        assertEquals(block, slot.ptsNs)
        assertEquals((1_000_000_000 / block).toInt(), slot.silenceBlocks)
        assertTrue(clock.place(0).drop)
        val next = clock.place(slot.ptsNs + (slot.silenceBlocks + 1) * block)
        assertEquals(slot.ptsNs + (slot.silenceBlocks + 1) * block, next.ptsNs)
    }

    @Test
    fun 曲は順に流し_読めない曲は飛ばし_全部だめなら知らせて終わる() {
        val a = Uri.parse("file:///a")
        val broken = Uri.parse("file:///broken")
        val b = Uri.parse("file:///b")
        val order = CopyOnWriteArrayList<Uri>()
        val failed = CountDownLatch(1)
        fun player(tracks: List<Uri>, loop: Boolean) = BgmPlayer(
            tracks,
            loop,
            { uri, output ->
                if (uri == broken) throw IOException("読めない")
                order += uri
                output.write(FloatArray(200) { 0.5f }, 100)
            },
            { failed.countDown() },
        )
        player(listOf(a, broken, b), loop = false).use { bgm ->
            val out = FloatArray(500)
            val until = System.nanoTime() + 5_000_000_000
            while (order.size < 2 && System.nanoTime() < until) Thread.sleep(1)
            Thread.sleep(20)
            bgm.read(out)
            assertEquals(listOf(a, b), order.toList())
            assertEquals(400, out.count { it == 0.5f })
            assertEquals(1, failed.count)
        }
        player(listOf(broken, broken), loop = true).use { assertTrue(failed.await(5, TimeUnit.SECONDS)) }
    }

    @Test
    fun 通知と動画の音量は別々に効く() {
        fun mixed(alert: Float, playlist: Float): Double {
            val block = AudioMixer.Block()
            block.alert.fill(0.2f)
            block.playlist.fill(0.1f)
            val mixer = AudioMixer()
            repeat(20) { mixer.mix(block, 1f, 0f, false, alertTarget = alert, playlistTarget = playlist) }
            return rms(block.out)
        }
        assertEquals(0.3, mixed(1f, 1f), 0.01)
        assertEquals(0.1, mixed(0f, 1f), 0.01)
        assertEquals(0.2, mixed(1f, 0f), 0.01)
    }
}
