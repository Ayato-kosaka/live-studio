package app.livecaster.stand

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.datastore.core.DataStoreFactory
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.AppGraph
import app.livecaster.FakeDevice
import app.livecaster.FakeForeground
import app.livecaster.FakeSignIn
import app.livecaster.REMOTE_CONTEXT
import app.livecaster.TestApp
import app.livecaster.core.Clock
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.fake.FakeEngine
import app.livecaster.feedback.FeedbackSender
import app.livecaster.data.LocalData
import app.livecaster.live.DefaultLiveParts
import app.livecaster.live.LiveParts
import app.livecaster.media.LiveEngine
import app.livecaster.remote.RemoteConfigRepository
import app.livecaster.showApp
import app.livecaster.store.AppSettingsSerializer
import app.livecaster.store.AssetStore
import app.livecaster.store.StreamKeyStore
import app.livecaster.stream.e2e.Clip
import app.livecaster.stream.e2e.Ffmpeg
import app.livecaster.ui.AppViewModel
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith

/**
 * 端末なしの通しの試験。画面・進行・YouTube の API・コメント・送信・記録は出荷するものと同じで、
 * 端末が要る映像の部品だけを、本物の符号化器（x264・AAC）で作った素材の再生に替える。
 */
@RunWith(AndroidJUnit4::class)
class StandOnJvmTest {
    @get:Rule
    val rule = createAndroidComposeRule<ComponentActivity>()

    @get:Rule
    val folder = TemporaryFolder()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default.limitedParallelism(1))
    private lateinit var stand: LiveStand

    @Before
    fun start() {
        Ffmpeg.requireInstalled()
        stand = LiveStand(StandOptions(folder.newFolder("received"))).also { it.start() }
    }

    @After
    fun stop() {
        scope.cancel()
        if (::stand.isInitialized) stand.close()
    }

    @Test
    fun theWholeWayWithARealReceiver() {
        val client = StandClient(stand.controlUrl)
        val graph = graph(client, Clip.make(folder.root, VideoCodec.H264, "360x640", seconds = 4, kbps = 800))
        graph.start()
        rule.showApp(rule.runOnUiThread<AppViewModel> { AppViewModel(graph) })
        StandFlow(rule, graph, client).run("360x640", firstRun = true)
    }

    private fun graph(client: StandClient, clip: Clip): AppGraph {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val directory = folder.newFolder("app")
        val target = client.state()
        val auth = FakeSignIn(token = target.accessToken)
        val data = LocalData(context, directory, File(directory, "recordings"), TestApp.KEY)
        val assets = AssetStore(context, File(directory, "assets"), data.studio)
        val real = DefaultLiveParts(context, auth, assets, data.studio, directory, target.youtube, clock = SteadyClock)
        val parts = object : LiveParts by real {
            override val engine: LiveEngine = ClipEngine(FakeEngine(real.clock, scope), clip)
        }
        return AppGraph(
            context = context,
            parts = parts,
            device = FakeDevice(),
            auth = auth,
            settings = DataStoreFactory.create(AppSettingsSerializer, scope = scope) { File(directory, "settings.json") },
            keys = StreamKeyStore(File(directory, "stream-key"), TestApp.KEY),
            assets = assets,
            data = data,
            remote = RemoteConfigRepository(url = "", directory = directory, context = REMOTE_CONTEXT),
            feedback = FeedbackSender(""),
            foreground = FakeForeground(),
            scope = scope,
            directory = directory,
            recordingDirectory = File(directory, "recordings"),
        )
    }
}

/** Robolectric の `SystemClock` は自分では進まないので、送信の時間切れや間隔に使えない。 */
private object SteadyClock : Clock {
    override fun monotonicMs() = System.nanoTime() / 1_000_000

    override fun epochMs() = System.currentTimeMillis()
}

/** [clip] を、実際の速さでくり返し流す。そのほかは [fake] のまま。 */
private class ClipEngine(private val fake: FakeEngine, private val clip: Clip) : LiveEngine by fake {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var feeding: Job? = null

    override fun addSink(sink: EncodedFrameSink) {
        sink.onVideoFormat(clip.video)
        sink.onAudioFormat(clip.audio)
        fake.addSink(sink)
    }

    override suspend fun start() {
        fake.start()
        val startNs = System.nanoTime()
        feeding = scope.launch {
            var shiftUs = 0L
            while (isActive) {
                for (frame in clip.frames) {
                    val ptsUs = frame.ptsUs + shiftUs
                    val waitMs = ptsUs / 1_000 - (System.nanoTime() - startNs) / 1_000_000
                    if (waitMs > 0) delay(waitMs)
                    fake.sinks.toList().forEach { it.onFrame(EncodedFrame(frame.kind, frame.data, ptsUs, frame.isKeyFrame)) }
                }
                shiftUs += clip.durationMs * 1_000
            }
        }
    }

    override suspend fun stop() {
        feeding?.cancelAndJoin()
        fake.stop()
    }

    override suspend fun release() {
        stop()
        fake.release()
    }
}
