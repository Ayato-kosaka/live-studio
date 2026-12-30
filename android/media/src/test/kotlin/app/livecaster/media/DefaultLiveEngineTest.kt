package app.livecaster.media

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.scene.Orientation
import kotlinx.coroutines.runBlocking
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertTrue

/** GPU の要らない範囲の、状態の移り変わり。動いているあいだのことは androidTest の EngineE2eTest で見る。 */
@RunWith(RobolectricTestRunner::class)
class DefaultLiveEngineTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val engine = DefaultLiveEngine(context, assets = { null })
    private val config = EngineConfig(
        Orientation.PORTRAIT,
        QualityState(ThermalLevel.NORMAL, Resolution.P1080, 30, 6_000, 15, BeautyCap.FULL, PreviewMode.FULL),
    )

    @Test
    fun 許可が無ければ投げずに失敗を出し放せばやり直せる() = runBlocking<Unit> {
        engine.prepare(config)
        assertEquals(EngineState.Failed(EngineFailure.PERMISSION), engine.state.value)
        engine.release()
        assertEquals(EngineState.Idle, engine.state.value)
        engine.close()
    }

    @Test
    fun 準備の前に始めるのは使い方の間違いとして断る() = runBlocking<Unit> {
        assertFailsWith<IllegalStateException> { engine.start() }
        engine.stop()
        assertEquals(EngineState.Idle, engine.state.value)
    }

    @Test
    fun 配信していないときの録画は投げずに失敗を出す() = runBlocking<Unit> {
        engine.startRecording(RecordingConfig(File("unused")))
        assertEquals(RecordingFailure.WRITE_ERROR, assertIs<RecordingState.Finished>(engine.recording.value).failure)
        engine.stopRecording()
    }

    @Test
    fun プリセットは名前が重ならず効果の範囲に収まる() {
        assertTrue(EffectPresets.all.map { it.id }.toSet().size == EffectPresets.all.size)
        assertTrue(EffectPresets.all.all { it.settings.preset == it.id && !it.settings.isNeutral })
        assertEquals(EffectPresets.all.first(), EffectPresets.find(EffectPresets.all.first().id))
    }
}
