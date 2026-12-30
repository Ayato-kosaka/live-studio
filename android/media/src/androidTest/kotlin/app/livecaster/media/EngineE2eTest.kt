package app.livecaster.media

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.SurfaceTexture
import android.media.ImageReader
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.os.HandlerThread
import android.webkit.WebResourceResponse
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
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
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.OverlayContent
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.TextStyle
import app.livecaster.media.input.FeedInput
import app.livecaster.media.input.FrameRequest
import app.livecaster.media.input.FrameSource
import app.livecaster.media.input.PatternSource
import app.livecaster.media.input.SyntheticInputs
import app.livecaster.media.input.feed.EncodedFeed
import app.livecaster.media.overlay.WebWidget
import java.io.File
import java.util.Collections
import kotlin.math.abs
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * 生成した絵と音 → 合成 → 符号化 → 受け手と録画ファイル、を端末（CI のエミュレーター）で通す。
 * カメラとマイク以外は、配信で使うものがそのまま動く。関数の名前は、APK に入れるので英字にしてある。
 */
@RunWith(AndroidJUnit4::class)
class EngineE2eTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val directory = File(context.cacheDir, "e2e")
    private var engine: DefaultLiveEngine? = null

    private val quality =
        QualityState(ThermalLevel.NORMAL, Resolution.P480, 30, 2_000, 15, BeautyCap.FULL, PreviewMode.FULL)

    private val camera = Layer.Camera("camera")
    private val scene = Scene("s", "s", layers = listOf(camera))

    @Before
    fun clean() {
        directory.deleteRecursively()
        directory.mkdirs()
    }

    @After
    fun close() {
        engine?.close()
    }

    private fun inputs(video: Uri? = null, frontAndBackTogether: Boolean = true) =
        SyntheticInputs(context, video, frontAndBackTogether = frontAndBackTogether, stallLimits = pacedStallLimits)

    private fun create(inputs: SyntheticInputs = inputs()) =
        DefaultLiveEngine(context, { directory.resolve(it).takeIf(File::exists) }, inputs).also { engine = it }

    private class Collector : EncodedFrameSink {
        val formats: MutableList<VideoFormat> = Collections.synchronizedList(ArrayList())
        val audioFormats: MutableList<AudioFormat> = Collections.synchronizedList(ArrayList())
        val frames: MutableList<EncodedFrame> = Collections.synchronizedList(ArrayList())

        override fun onVideoFormat(format: VideoFormat) {
            formats += format
        }

        override fun onAudioFormat(format: AudioFormat) {
            audioFormats += format
        }

        override fun onFrame(frame: EncodedFrame) {
            frames += frame
        }

        fun of(kind: EncodedFrame.Kind) = synchronized(frames) { frames.filter { it.kind == kind } }
    }

    private suspend fun DefaultLiveEngine.ready(orientation: Orientation = Orientation.PORTRAIT) {
        prepare(EngineConfig(orientation, quality))
        assertEquals(EngineState.Ready, state.value)
    }

    private suspend fun waitFor(what: String, timeoutMs: Long = 20_000, condition: () -> Boolean) {
        try {
            withTimeout(timeoutMs * pace) { while (!condition()) delay(50) }
        } catch (e: kotlinx.coroutines.TimeoutCancellationException) {
            throw AssertionError("待っても来ない: $what", e)
        }
    }

    /** 符号化で少しずれる。白・黒はどの色にも似ていないとみなせる幅にする。 */
    private fun near(expected: Int, actual: Int) = listOf(
        abs(Color.red(expected) - Color.red(actual)),
        abs(Color.green(expected) - Color.green(actual)),
        abs(Color.blue(expected) - Color.blue(actual)),
    ).all { it < 60 }

    private fun assertColor(expected: Int, actual: Int, where: String) =
        assertTrue("$where: 欲しい ${Integer.toHexString(expected)} 実際 ${Integer.toHexString(actual)}", near(expected, actual))

    /** 失敗したときは、そのときの絵を残す。 */
    private suspend fun Screen.waitFor(what: String, x: Float, y: Float, color: Int, timeoutMs: Long = 20_000) = try {
        waitFor(what, timeoutMs) { picture?.let { near(color, it.at(x, y)) } == true }
    } catch (e: AssertionError) {
        throw AssertionError("$what: 最後の絵は ${picture?.let { savePicture(it, "wait-$what") } ?: "無い"}（$count 枚）", e)
    }

    private fun Screen.assertColor(expected: Int, x: Float, y: Float, where: String) {
        val now = checkNotNull(picture)
        if (!near(expected, now.at(x, y))) savePicture(now, "color-$where")
        assertColor(expected, now.at(x, y), where)
    }

    private fun frameAt(file: File, ms: Long): Bitmap = MediaMetadataRetriever().use { r ->
        r.setDataSource(file.path)
        checkNotNull(r.getFrameAtTime(ms * 1_000, MediaMetadataRetriever.OPTION_CLOSEST))
    }

    private fun Bitmap.at(x: Float, y: Float) = getPixel((x * width).toInt(), (y * height).toInt())

    @Test
    fun generatedPicture_isComposedEncodedAndRecorded() = runBlocking<Unit> {
        val engine = create()
        val sink = Collector()
        engine.addSink(sink)
        val box = TextStyle(size = 0.2f, color = "#FFFFFF00", outlineColor = null, backgroundColor = "#FFFF00FF")
        engine.setScene(
            scene.copy(
                layers = listOf(
                    camera,
                    Layer.CameraPip("pip", Frame(0.7f, 0.7f, 0.25f, 0.25f), cornerRadius = 0f),
                    Layer.Text("text", Frame(0.05f, 0.2f, 0.4f, 0.2f), text = "■■", style = box),
                ),
            ),
        )
        engine.setEffects(EffectSettings(smoothing = 0.5f, warmth = 0.1f))
        engine.ready()
        engine.start()
        engine.startRecording(RecordingConfig(directory, minFreeBytes = 10_000_000))
        waitFor("5秒ぶんの映像") { (sink.of(EncodedFrame.Kind.VIDEO).lastOrNull()?.ptsUs ?: 0) > 5_000_000L * pace }
        engine.stop()
        assertEquals(EngineState.Ready, engine.state.value)

        // 受け手: 形は1回、キーフレームから始まり、時刻は戻らず、キーフレームは2秒ごと。
        assertEquals(1, sink.formats.size)
        assertEquals(480 to 848, sink.formats[0].width to sink.formats[0].height)
        assertEquals(48_000, sink.audioFormats.single().sampleRate)
        val video = sink.of(EncodedFrame.Kind.VIDEO)
        assertTrue(video.first().isKeyFrame)
        assertTrue(video.zipWithNext().all { (a, b) -> b.ptsUs > a.ptsUs })
        val keys = video.filter { it.isKeyFrame }.map { it.ptsUs }
        assertTrue("キーフレーム $keys", keys.size >= 2 && keys.zipWithNext().all { (a, b) -> b - a < 3_000_000L * pace })
        for (frame in video) {
            assertEquals(listOf<Byte>(0, 0, 0, 1), frame.data.take(4))
            assertTrue(frame.data[4].toInt() and 0x1f in setOf(1, 5, 6))
        }
        val audio = sink.of(EncodedFrame.Kind.AUDIO)
        assertTrue(audio.zipWithNext().all { (a, b) -> b.ptsUs - a.ptsUs in 1..120_000L * pace })
        assertTrue("音と映像のずれ", abs(audio.last().ptsUs - video.last().ptsUs) < 500_000L * pace)

        // 録画: 再生でき、絵の向きと重なりが正しい。
        val done = engine.recording.value as RecordingState.Finished
        assertNull(done.failure)
        val file = done.files.single()
        MediaMetadataRetriever().use { r ->
            r.setDataSource(file.path)
            val duration = checkNotNull(r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)).toLong()
            assertTrue("長さ $duration", duration in 3_000L * pace..9_000L * pace)
            assertEquals("yes", r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO))
        }
        val picture = frameAt(file, 2_500L * pace)
        assertColor(Color.WHITE, picture.at(0.5f, 0.05f), "上の白い帯")
        assertColor(Color.GREEN, picture.at(0.5f, 0.95f), "後ろのカメラの地")
        assertColor(Color.BLUE, picture.at(0.82f, 0.9f), "小窓は前のカメラ")
        val textRow = (0 until picture.width / 2).map { picture.getPixel(it, (picture.height * 0.3f).toInt()) }
        if (textRow.none { Color.red(it) > 190 && Color.blue(it) > 190 && Color.green(it) < 90 }) {
            throw AssertionError("文字の下地が無い。録画の1コマは ${savePicture(picture, "文字の下地")}")
        }
    }

    /** 自分の送り出しを外部カメラの代わりに受け、端末の復号器で戻した絵が場面に映ること。 */
    @Test
    fun encodedFeed_isDecodedIntoTheSceneAndDisappearsWhenItEnds() = runBlocking<Unit> {
        Screen(480, 848).use { screen ->
            EncodedFeed().use { feed ->
                val engine = create()
                val box = Frame(0.6f, 0.6f, 0.3f, 0.3f)
                engine.setScene(scene.copy(layers = listOf(camera, Layer.Feed("feed", box, source = FeedSource.EXTERNAL_CAMERA))))
                engine.setFeed(FeedSource.EXTERNAL_CAMERA, feed)
                engine.attachPreview(screen.surface, screen.width, screen.height)
                engine.ready()
                engine.addSink(feed)
                engine.start()
                // 絵のいちばん上にある白い帯が、箱の中のいちばん上に来る。
                waitFor("復号した絵") { screen.picture?.let { Color.red(it.at(0.75f, 0.615f)) > 190 && Color.blue(it.at(0.75f, 0.615f)) > 190 } == true }
                engine.removeSink(feed)
                feed.onEnded()
                waitFor("切れたら消える") { screen.picture?.let { Color.red(it.at(0.75f, 0.615f)) < 90 } == true }
                engine.stop()
                assertEquals(EngineState.Ready, engine.state.value)
            }
        }
    }

    @Test
    fun switchingCamera_neverStopsTheStream() = runBlocking<Unit> {
        val engine = create(inputs(frontAndBackTogether = false))
        val sink = Collector()
        engine.addSink(sink)
        engine.setScene(scene)
        engine.ready()
        engine.start()
        engine.startRecording(RecordingConfig(directory, minFreeBytes = 10_000_000))
        waitFor("2秒") { (sink.of(EncodedFrame.Kind.VIDEO).lastOrNull()?.ptsUs ?: 0) > 2_000_000L * pace }
        engine.setScene(scene.copy(layers = listOf(camera.copy(facing = CameraFacing.FRONT))))
        waitFor("5秒") { (sink.of(EncodedFrame.Kind.VIDEO).lastOrNull()?.ptsUs ?: 0) > 5_000_000L * pace }
        engine.stop()

        val gap = sink.of(EncodedFrame.Kind.VIDEO).zipWithNext { a, b -> b.ptsUs - a.ptsUs }.max()
        assertTrue("映像の空き ${gap / 1_000} ミリ秒", gap < 1_000_000L * pace)
        val file = (engine.recording.value as RecordingState.Finished).files.single()
        assertColor(Color.GREEN, frameAt(file, 500).at(0.5f, 0.9f), "切り替える前")
        assertColor(Color.BLUE, frameAt(file, 4_000L * pace).at(0.5f, 0.9f), "切り替えた後")
    }

    private fun Collector.longestGapUs() = of(EncodedFrame.Kind.VIDEO).zipWithNext { a, b -> b.ptsUs - a.ptsUs }.max()

    /** 小窓を足す・入れ替える・外すあいだ、送信が途切れず、時刻が戻らないこと。 */
    @Test
    fun swappingTheInset_neverStopsTheStream() = runBlocking<Unit> {
        Screen(480, 848).use { screen ->
            val engine = create()
            val sink = Collector()
            engine.addSink(sink)
            engine.attachPreview(screen.surface, screen.width, screen.height)
            engine.setScene(scene)
            engine.ready()
            engine.start()
            val pip = Layer.CameraPip("pip", Frame(0.6f, 0.6f, 0.3f, 0.3f), cornerRadius = 0f)
            engine.setScene(scene.copy(layers = listOf(camera, pip)))
            waitFor("小窓に前のカメラ") { screen.picture?.let { Color.blue(it.at(0.75f, 0.85f)) > 190 && Color.green(it.at(0.2f, 0.9f)) > 190 } == true }
            assertEquals(InsetMode.MOVING, engine.inset.value.mode)
            engine.setScene(scene.copy(layers = listOf(camera.copy(facing = CameraFacing.FRONT), pip)))
            waitFor("入れ替わる") { screen.picture?.let { Color.green(it.at(0.75f, 0.85f)) > 190 && Color.blue(it.at(0.2f, 0.9f)) > 190 } == true }
            engine.setScene(scene)
            waitFor("外れる") { engine.inset.value.mode == InsetMode.OFF }
            Thread.sleep(1_000)
            engine.stop()
            val video = sink.of(EncodedFrame.Kind.VIDEO)
            assertTrue(video.zipWithNext().all { (a, b) -> b.ptsUs > a.ptsUs })
            assertTrue("映像の空き ${sink.longestGapUs() / 1_000} ミリ秒", sink.longestGapUs() < 1_000_000)
        }
    }

    /** 前後を同時に使えない端末では、撮って戻し、写真を小窓に出すこと。 */
    @Test
    fun insetPhoto_isTakenWithoutStoppingTheStream() = runBlocking<Unit> {
        Screen(480, 848).use { screen ->
            val engine = create(SyntheticInputs(context, frontAndBackTogether = false))
            val sink = Collector()
            engine.addSink(sink)
            engine.attachPreview(screen.surface, screen.width, screen.height)
            engine.setScene(scene)
            engine.ready()
            engine.start()
            val pip = Layer.CameraPip("pip", Frame(0.6f, 0.6f, 0.3f, 0.3f), cornerRadius = 0f)
            engine.setScene(scene.copy(layers = listOf(camera, pip)))
            waitFor("写真になる") { engine.inset.value.let { it.mode == InsetMode.PHOTO && it.photoAtMs != null } }
            waitFor("前の写真と後ろの映像") { screen.picture?.let { Color.blue(it.at(0.75f, 0.85f)) > 190 && Color.green(it.at(0.2f, 0.9f)) > 190 } == true }
            val first = engine.inset.value.photoAtMs
            engine.refreshInset()
            waitFor("撮り直す") { engine.inset.value.let { it.mode == InsetMode.PHOTO && it.photoAtMs != first } }
            engine.stop()
            assertTrue("映像の空き ${sink.longestGapUs() / 1_000} ミリ秒", sink.longestGapUs() < 1_000_000)
        }
    }

    @Test
    fun loweringResolution_keepsTimeAndSplitsRecording() = runBlocking<Unit> {
        val engine = create()
        val sink = Collector()
        engine.addSink(sink)
        engine.setScene(scene)
        engine.prepare(EngineConfig(Orientation.LANDSCAPE, quality.copy(resolution = Resolution.P720)))
        engine.start()
        engine.startRecording(RecordingConfig(directory, minFreeBytes = 10_000_000))
        waitFor("2秒") { (sink.of(EncodedFrame.Kind.VIDEO).lastOrNull()?.ptsUs ?: 0) > 2_000_000 }
        engine.applyQuality(quality.copy(videoBitrateKbps = 800, fps = 15, widgetFps = 0, beauty = BeautyCap.OFF))
        waitFor("新しい形") { sink.formats.size == 2 }
        val before = sink.of(EncodedFrame.Kind.VIDEO).last().ptsUs
        waitFor("そのあと2秒") { sink.of(EncodedFrame.Kind.VIDEO).last().ptsUs > before + 2_000_000 }
        engine.stop()

        assertEquals(listOf(1280 to 720, 848 to 480), sink.formats.map { it.width to it.height })
        val video = sink.of(EncodedFrame.Kind.VIDEO)
        assertTrue(video.zipWithNext().all { (a, b) -> b.ptsUs > a.ptsUs })
        val tail = video.filter { it.ptsUs > before + 500_000 }
        val fps = (tail.size - 1) * 1e6 / (tail.last().ptsUs - tail.first().ptsUs)
        assertTrue("コマ数 $fps", fps < 18)
        val files = (engine.recording.value as RecordingState.Finished).files
        assertEquals(2, files.size)
        assertEquals(listOf(1280, 848), files.map { frameAt(it, 300).width })
    }

    /** プレビューの代わりに、画素を読める面を置く。 */
    private class Screen(val width: Int, val height: Int) : AutoCloseable {
        private val thread = HandlerThread("screen").apply { start() }
        private val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 3)

        @Volatile
        var picture: Bitmap? = null

        @Volatile
        var count = 0
        val surface get() = reader.surface

        init {
            reader.setOnImageAvailableListener({ r ->
                r.acquireLatestImage()?.use { image ->
                    val plane = image.planes[0]
                    val padded = Bitmap.createBitmap(plane.rowStride / plane.pixelStride, height, Bitmap.Config.ARGB_8888)
                    padded.copyPixelsFromBuffer(plane.buffer)
                    picture = Bitmap.createBitmap(padded, 0, 0, width, height)
                    count++
                }
            }, Handler(thread.looper))
        }

        /** 読んでいる途中で閉じると落ちるので、読むスレッドで閉じる。 */
        override fun close() {
            Handler(thread.looper).post(reader::close)
            thread.quitSafely()
            thread.join()
        }
    }

    @Test
    fun preview_showsTheComposedPictureAndCanComeAndGo() = runBlocking<Unit> {
        Screen(300, 300).use { screen ->
            val engine = create()
            val sink = Collector()
            engine.addSink(sink)
            engine.setScene(scene)
            engine.attachPreview(screen.surface, screen.width, screen.height)
            engine.ready()
            screen.waitFor("プレビュー", 0.5f, 0.9f, Color.GREEN)
            // 縦の映像を正方形の画面に入れるので、両脇は黒。
            screen.assertColor(Color.BLACK, 0.05f, 0.5f, "余白")
            engine.start()
            waitFor("配信") { sink.of(EncodedFrame.Kind.VIDEO).size > 30 }
            engine.detachPreview(screen.surface)
            val shown = screen.count
            val sent = sink.of(EncodedFrame.Kind.VIDEO).size
            waitFor("外しても続く") { sink.of(EncodedFrame.Kind.VIDEO).size > sent + 30 }
            assertTrue("外したあとに描いた", screen.count - shown <= 2)
            engine.stop()
        }
    }

    @Test
    fun pinnedComment_appearsOnlyWhilePinned() = runBlocking<Unit> {
        Screen(480, 848).use { screen ->
            val engine = create()
            val style = TextStyle(size = 0.1f, backgroundColor = "#FFFF0000", outlineColor = null)
            engine.setScene(
                scene.copy(layers = listOf(camera, Layer.PinnedComment("p", Frame(0.1f, 0.6f, 0.8f, 0.2f), style = style))),
            )
            engine.attachPreview(screen.surface, screen.width, screen.height)
            engine.ready()
            fun hasRed() = screen.picture?.let { p -> (40 until 440).any { Color.red(p.getPixel(it, 594)) > 200 && Color.green(p.getPixel(it, 594)) < 60 } }
            waitFor("絵") { hasRed() == false }
            engine.setOverlay(OverlayContent(ChatEvent.Text("1", 0, ChatAuthor("UC", "名前"), "固定したコメント")))
            waitFor("固定") { hasRed() == true }
            engine.setOverlay(OverlayContent())
            waitFor("外す") { hasRed() == false }
        }
    }

    @Test
    fun webWidget_isTransparentUpdatesAndStopsWhenTold() = runBlocking<Unit> {
        val page = """
            <html><body style="margin:0;background:transparent">
            <div id="b" style="width:200px;height:200px;background:#ff0000"></div>
            <script>let n=0;function next(){b.style.background=['#ff0000','#ff00ff','#0000ff'][++n%3];setTimeout(next,2000+17*n)}
            setTimeout(next,2000)</script>
            </body></html>
        """.trimIndent()
        val created = DefaultLiveEngine(
            context,
            { null },
            inputs(),
            BootClock,
            { ctx, widgetPage, surface ->
                WebWidget(ctx, widgetPage, surface, intercept = {
                    WebResourceResponse("text/html", "utf-8", page.byteInputStream())
                }).also { it.open(15) }
            },
        ).also { engine = it }
        Screen(480, 848).use { screen ->
            val widget = Layer.Widget("w", Frame(0f, 0.6f, 1f, 0.3f), url = "https://widget.invalid/", pageWidth = 400, pageHeight = 200)
            created.setScene(scene.copy(layers = listOf(camera, widget)))
            created.attachPreview(screen.surface, screen.width, screen.height)
            created.ready()
            screen.waitFor("ウィジェット", 0.25f, 0.75f, Color.RED, 40_000)
            // 何も描いていない右半分は、下のカメラが見える。
            screen.waitFor("透明なところ", 0.75f, 0.75f, Color.GREEN)
            // 200画素の箱が、400画素のページのちょうど半分。端末の画面の細かさで拡大されると、はみ出してくる。
            screen.assertColor(Color.GREEN, 0.53f, 0.75f, "箱の右どなり")
            // 2秒ほどの間に1回だけ描き直すページ。通知が消えた最後の1コマのような、続きの無い変化が1つも抜けないこと。
            // 間隔を1コマずつずらすのは、画面の書き換えの拍との当たり方を変えるため。
            val colors = listOf(Color.RED, Color.MAGENTA, Color.BLUE)
            val seen = mutableListOf<Int>()
            waitFor("ウィジェットの7つの絵") {
                val now = colors.indexOfFirst { near(it, checkNotNull(screen.picture).at(0.25f, 0.75f)) }
                if (now >= 0 && now != seen.lastOrNull()) seen += now
                seen.size == 7
            }
            assertTrue("順番に全部届く: $seen", seen.zipWithNext().all { (a, b) -> b == (a + 1) % 3 })

            created.applyQuality(quality.copy(widgetFps = 0))
            delay(1_000)
            val frozen = checkNotNull(screen.picture).at(0.25f, 0.75f)
            // この間に、ページは必ず1回は変わっている。
            repeat(30) {
                delay(100)
                assertColor(frozen, checkNotNull(screen.picture).at(0.25f, 0.75f), "止めた絵")
            }
        }
    }

    @Test
    fun outsideVideo_isDrawnOnlyWhileInTheScene() = runBlocking<Unit> {
        Screen(480, 848).use { screen ->
            val engine = create()
            engine.setScene(scene)
            engine.attachPreview(screen.surface, screen.width, screen.height)
            var opened = 0
            lateinit var toEngine: FrameSource.Listener
            engine.setFeed(FeedSource.EXTERNAL_CAMERA, object : FeedInput {
                override val audio = null

                override fun createVideo(): FrameSource {
                    opened++
                    val pattern = PatternSource(CameraFacing.FRONT)
                    return object : FrameSource by pattern {
                        override fun open(output: SurfaceTexture, request: FrameRequest, listener: FrameSource.Listener) {
                            toEngine = listener
                            pattern.open(output, request, listener)
                        }
                    }
                }
            })
            engine.ready()
            waitFor("カメラの絵") { screen.picture != null }
            assertEquals(0, opened)

            val feed = Layer.Feed("f", Frame(0.5f, 0.5f, 0.5f, 0.5f), source = FeedSource.EXTERNAL_CAMERA, fill = true)
            engine.setScene(scene.copy(layers = listOf(camera, feed)))
            screen.waitFor("外の映像", 0.55f, 0.95f, Color.BLUE)
            screen.assertColor(Color.GREEN, 0.25f, 0.95f, "カメラ")

            toEngine.onProblem(EngineFailure.CAMERA)
            screen.waitFor("切れたら消える", 0.55f, 0.95f, Color.GREEN)
            assertEquals(setOf(EngineFailure.FEED), engine.problems.value.active)
            assertEquals(EngineState.Ready, engine.state.value)
            toEngine.onProblem(null)
            screen.waitFor("つながると戻る", 0.55f, 0.95f, Color.BLUE)

            engine.setFeed(FeedSource.EXTERNAL_CAMERA, null)
            screen.waitFor("外したあと", 0.55f, 0.95f, Color.GREEN)
        }
    }

    @Test
    fun recordedFile_canReplaceTheCamera() = runBlocking<Unit> {
        val first = create()
        first.setScene(scene)
        first.ready()
        first.start()
        first.startRecording(RecordingConfig(directory.resolve("first"), minFreeBytes = 10_000_000))
        waitFor("録画") { (first.recording.value as? RecordingState.On)?.bytes?.let { it > 200_000 } == true }
        delay(2_000)
        first.stop()
        val source = (first.recording.value as RecordingState.Finished).files.single()
        first.close()
        assertNotNull(trackOf(source, "video/"))

        Screen(480, 848).use { screen ->
            val second = create(inputs(video = Uri.fromFile(source)))
            second.setScene(scene)
            second.attachPreview(screen.surface, screen.width, screen.height)
            second.ready()
            screen.waitFor("ファイルの絵", 0.5f, 0.9f, Color.GREEN)
            screen.assertColor(Color.WHITE, 0.5f, 0.05f, "上の白い帯")
        }
    }

    private fun trackOf(file: File, prefix: String): MediaFormat? {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.path)
            return (0 until extractor.trackCount).map(extractor::getTrackFormat)
                .firstOrNull { it.getString(MediaFormat.KEY_MIME)?.startsWith(prefix) == true }
        } finally {
            extractor.release()
        }
    }
}
