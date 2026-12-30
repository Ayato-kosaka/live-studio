package app.livecaster.media

import android.Manifest
import android.content.Context
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.atomic.AtomicInteger

/** Camera2 と AudioRecord を本当に開く。エミュレーターでは模擬のカメラとマイクにつながる。 */
@RunWith(AndroidJUnit4::class)
class DeviceCameraTest {
    @get:Rule
    val permission: GrantPermissionRule =
        GrantPermissionRule.grant(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO)

    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext

    private class Counter : EncodedFrameSink {
        val video = AtomicInteger()
        val audio = AtomicInteger()

        override fun onVideoFormat(format: VideoFormat) = Unit

        override fun onAudioFormat(format: AudioFormat) = Unit

        override fun onFrame(frame: EncodedFrame) {
            (if (frame.kind == EncodedFrame.Kind.VIDEO) video else audio).incrementAndGet()
        }
    }

    @Test
    fun realCameraAndMic_reachTheSink() = runBlocking<Unit> {
        val engine = DefaultLiveEngine(context, { null })
        assumeTrue("カメラの無い端末", engine.capabilities.cameras.isNotEmpty())
        val counter = Counter()
        engine.addSink(counter)
        val quality =
            QualityState(ThermalLevel.NORMAL, Resolution.P480, 30, 1_500, 15, BeautyCap.FULL, PreviewMode.OFF)
        engine.prepare(EngineConfig(Orientation.PORTRAIT, quality))
        assertEquals(EngineState.Ready, engine.state.value)
        engine.start()
        withTimeout(30_000) { while (counter.video.get() < 45 || counter.audio.get() < 60) delay(100) }
        assertTrue("カメラから届いている", engine.stats.value.capturedFps > 0f)

        val facings = engine.capabilities.cameras.map { it.facing }
        if (facings.containsAll(CameraFacing.entries)) {
            engine.setScene(Scene("f", "f", layers = listOf(Layer.Camera("c", facing = CameraFacing.FRONT))))
            engine.setCameraControls(CameraControls(zoom = 2f, exposureEv = 1f, torch = true))
            val before = counter.video.get()
            withTimeout(30_000) { while (counter.video.get() < before + 45) delay(100) }
        }
        engine.stop()
        engine.release()
        assertEquals(EngineState.Idle, engine.state.value)
        engine.close()
    }
}
