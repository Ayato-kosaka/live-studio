package app.livecaster.input

import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.core.Clock
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.addLayer
import app.livecaster.core.scene.setLayerVisible
import app.livecaster.scene.withScene
import app.livecaster.store.SecretStore
import app.livecaster.stream.e2e.Ffmpeg
import app.livecaster.stream.receive.ReceiveProblem
import app.livecaster.ui.NewLayers
import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** 設定から受信まで。送る側は ffmpeg の本物。 */
@RunWith(AndroidJUnit4::class)
class ExternalCameraTest {
    private val scope = CoroutineScope(Dispatchers.Default.limitedParallelism(1) + SupervisorJob())
    private val clock = object : Clock {
        override fun monotonicMs() = System.nanoTime() / 1_000_000

        override fun epochMs() = System.currentTimeMillis()
    }
    private lateinit var app: TestApp
    private val camera get() = app.graph.externalCamera
    private var sender: Process? = null

    @Before
    fun 用意() = runBlocking {
        app = TestApp(scope, Dispatchers.IO, clock = clock)
        app.graph.start()
        app.change { it.copy(externalCamera = true) }
        assertTrue(app.data.secrets.write(SecretStore.CAMERA_KEY, KEY))
    }

    @After
    fun 片づける() {
        sender?.destroyForcibly()?.waitFor()
        scope.cancel()
    }

    private suspend fun until(what: (ExternalCameraState) -> Boolean) = withTimeout(20_000) { camera.state.first(what) }

    private fun send(address: String, key: String, codec: String = "libx264") {
        sender = ProcessBuilder(
            "ffmpeg", "-v", "error", "-nostdin", "-re", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30", "-f", "lavfi", "-i", "sine=sample_rate=48000",
            "-c:v", codec, "-g", "30", "-pix_fmt", "yuv420p", "-c:a", "aac", "-f", "flv", "${address.replace("192.168.1.20", "127.0.0.1")}/$key",
        ).redirectErrorStream(true).redirectOutput(File("/dev/null")).start()
    }

    @Test
    fun 使っているあいだだけ待ち受け_場面に出しているときだけ映像をつなぐ() = runBlocking<Unit> {
        Ffmpeg.requireInstalled()
        assertEquals(ExternalCameraState(), camera.state.value)
        app.graph.controller.openPreview()
        val address = until { it.address != null }.address!!
        assertTrue(address.startsWith("rtmp://192.168.1.20:19"), address)
        assertNull(app.parts.engine.feeds[FeedSource.EXTERNAL_CAMERA])

        val layer = NewLayers.externalCamera(app.graph.scenes.collection.value.active.orientation)
        app.graph.scenes.update { it.withScene(it.active.addLayer(layer)) }
        withTimeout(5_000) { while (app.parts.engine.feeds.isEmpty()) delay(20) }

        send(address, KEY)
        until { it.connected }
        sender!!.destroy()
        assertNull(until { !it.connected }.problem)
        assertTrue(camera.state.value.listening)

        app.graph.scenes.update { it.withScene(it.active.setLayerVisible(layer.id, false)) }
        withTimeout(5_000) { while (app.parts.engine.feeds.isNotEmpty()) delay(20) }

        app.change { it.copy(externalCamera = false) }
        until { !it.listening }
    }

    @Test
    fun 使えない映像は_理由を出す() = runBlocking<Unit> {
        Ffmpeg.requireInstalled()
        app.graph.controller.openPreview()
        send(until { it.address != null }.address!!, KEY, codec = "flv1")
        assertEquals(ReceiveProblem.CODEC, until { it.problem != null }.problem)
    }

    @Test
    fun 許可が無いあいだは待ち受けず_下りたら始める() = runBlocking<Unit> {
        app.network.allowed = false
        app.graph.controller.openPreview()
        delay(500)
        assertEquals(ExternalCameraState(), camera.state.value)
        app.network.allowed = true
        camera.onPermissionChanged()
        until { it.listening }
    }

    private companion object {
        const val KEY = "TESTKEY2"
    }
}
