package app.livecaster.input

import android.os.ParcelFileDescriptor
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.core.Clock
import app.livecaster.core.control.ThermalStatus
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.TextStyle
import app.livecaster.core.youtube.Secret
import app.livecaster.live.StartRequest
import app.livecaster.media.EngineFailure
import app.livecaster.media.EngineProblems
import app.livecaster.scene.withScene
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
class CaptionsTest {
    private suspend fun TestScope.app(on: Boolean = true, support: SpeechSupport = SpeechSupport.READY): TestApp {
        val clock = object : Clock {
            override fun monotonicMs() = testScheduler.currentTime

            override fun epochMs() = testScheduler.currentTime
        }
        val app = TestApp(backgroundScope, StandardTestDispatcher(testScheduler), clock = clock)
        app.speech.support = support
        app.graph.start()
        app.graph.controller.openPreview()
        runCurrent()
        app.captions(on)
        runCurrent()
        return app
    }

    private suspend fun TestApp.captions(on: Boolean) = graph.scenes.update { it.withScene(it.active.withCaptions(on)) }

    private val TestApp.caption get() = parts.engine.overlay.caption
    private val TestApp.state get() = graph.captions.state.value
    private val TestApp.session get() = speech.sessions.last()

    @Test
    fun 場面に出しているあいだだけ聞き取り_話し終えたら消す() = runTest {
        val app = app(on = false)
        assertNull(app.parts.engine.micTap)
        assertTrue(app.speech.sessions.isEmpty())
        app.captions(true)
        runCurrent()
        assertNotNull(app.parts.engine.micTap)
        app.session.listener.onPartial("今日は")
        app.session.listener.onPartial("今日は川沿いを歩きます")
        advanceTimeBy(300)
        assertEquals("今日は川沿いを歩きます", app.caption)
        advanceTimeBy(4_500)
        assertNull(app.caption)

        app.session.listener.onFinal("戻ってきました")
        advanceTimeBy(300)
        app.captions(false)
        runCurrent()
        assertNull(app.caption)
        assertNull(app.parts.engine.micTap)
        assertTrue(app.session.closed)
    }

    @Test
    fun 使えない端末では始めない() = runTest {
        val app = app(support = SpeechSupport.NONE)
        assertTrue(app.speech.sessions.isEmpty())
        assertFalse(app.state.running)
    }

    @Test
    fun 認識が終わっても始め直し_届かないまま続いたらやめる() = runTest {
        val app = app()
        repeat(3) {
            app.session.listener.onPartial("はい")
            app.session.listener.onEnd()
            advanceTimeBy(600)
        }
        assertEquals(4, app.speech.sessions.size)
        repeat(20) {
            app.session.listener.onEnd()
            advanceTimeBy(9_000)
        }
        assertEquals(8, app.speech.sessions.size)
        assertTrue(app.state.failed)
        assertFalse(app.state.running)
        assertNull(app.parts.engine.micTap)

        app.graph.captions.retry()
        runCurrent()
        assertEquals(9, app.speech.sessions.size)
        assertTrue(app.state.running)
    }

    @Test
    fun 長く黙っていただけなら_やめない() = runTest {
        val app = app()
        repeat(20) {
            advanceTimeBy(30_000)
            app.session.listener.onEnd()
            advanceTimeBy(600)
        }
        assertFalse(app.state.failed)
        assertTrue(app.state.running)
    }

    @Test
    fun 本体が熱いあいだは休み_冷めたら戻る() = runTest {
        val app = app()
        app.graph.keys.save(Secret("abcd-efgh-1234"))
        app.graph.controller.start(StartRequest.StreamKey)
        runCurrent()
        assertTrue(app.state.running)
        app.device.state.value = app.device.state.value.copy(thermal = ThermalStatus.SEVERE)
        advanceTimeBy(5_000)
        assertTrue(app.state.cooling, "${app.graph.controller.status.value.quality?.thermalLevel}")
        assertFalse(app.state.running)
        assertNull(app.parts.engine.micTap)
        app.device.state.value = app.device.state.value.copy(thermal = ThermalStatus.NONE)
        advanceTimeBy(30 * 60_000)
        assertFalse(app.state.cooling, "${app.graph.controller.status.value.quality?.thermalLevel}")
        assertTrue(app.state.running)
    }

    @Test
    fun マイクを奪われたら_字幕の方をやめる() = runTest {
        val app = app()
        app.parts.engine.problems.value = EngineProblems(setOf(EngineFailure.MICROPHONE))
        runCurrent()
        assertTrue(app.state.failed)
        assertNull(app.parts.engine.micTap)
    }

    @Test
    fun 受け手が止まっていても_音を渡す側は待たない() {
        val audio = SpeechAudio()
        val block = ShortArray(1_024) { 1_000 }
        val started = System.nanoTime()
        repeat(2_000) { audio.onMic(block) }
        assertTrue(System.nanoTime() - started < 1_000_000_000)
        audio.close()
    }

    @Test
    fun 渡した音は_16kHzになって順に届く() {
        val audio = SpeechAudio()
        val input = ParcelFileDescriptor.AutoCloseInputStream(audio.readable)
        audio.onMic(ShortArray(3_072) { 8_000 })
        val got = ByteArray(2_048)
        var read = 0
        while (read < got.size) {
            // Robolectric のパイプは中身がファイルなので、まだ届いていないと -1 を返す。
            val more = input.read(got, read, got.size - read)
            if (more > 0) read += more else Thread.sleep(5)
        }
        val last = (got[got.size - 1].toInt() shl 8) or (got[got.size - 2].toInt() and 0xFF)
        assertTrue(abs(last - 8_000) <= 1, "$last")
        audio.close()
    }

    @Test
    fun 声の高さは残し_折り返す高さは削る() {
        fun level(hz: Int): Double {
            val decimator = Decimator()
            val samples = ShortArray(48_000) { (sin(2 * PI * hz * it / 48_000) * 10_000).toInt().toShort() }
            // 1,024 ずつ渡しても、つなぎ目で乱れない。
            val out = samples.toList().chunked(1_024).flatMap { decimator.process(it.toShortArray()).toList() }
            assertEquals(32_000, out.size)
            val values = out.chunked(2).drop(100).map { (low, high) -> ((high.toInt() shl 8) or (low.toInt() and 0xFF)).toDouble() }
            return sqrt(values.sumOf { it * it } / values.size * 2)
        }
        assertTrue(level(1_000) in 9_800.0..10_200.0)
        assertTrue(level(4_000) > 9_000)
        assertTrue(level(12_000) < 200, "${level(12_000)}")
    }

    @Test
    fun 字幕は2行に収め_出した行は動かさない() {
        val text = CaptionText(perLine = 5)
        text.accept("あいうえおかき", 0)
        assertEquals("あいうえお\nかき", text.at(0))
        text.accept("あいうえおかきくけこさし", 10)
        assertEquals("かきくけこ\nさし", text.at(10))
        assertNull(text.at(5_000))
    }

    @Test
    fun 行の長さは枠と字の大きさで決まる() {
        val portrait = newCaptions(Orientation.PORTRAIT)
        assertEquals(17, portrait.perLine(Orientation.PORTRAIT))
        assertEquals(20, newCaptions(Orientation.LANDSCAPE).perLine(Orientation.LANDSCAPE))
        assertEquals(8, portrait.copy(style = TextStyle(size = 0.1f)).perLine(Orientation.PORTRAIT))
    }
}
