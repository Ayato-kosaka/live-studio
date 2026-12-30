package app.livecaster.media.encode

import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.media.LogSink
import app.livecaster.media.audio
import app.livecaster.media.audioFormat
import app.livecaster.media.video
import app.livecaster.media.videoFormat
import org.junit.Test
import kotlin.test.assertEquals

class SinkHubTest {
    private var requests = 0
    private val errors = ArrayList<Throwable>()
    private val hub = SinkHub(requestKeyFrame = { requests++ }, onSinkError = { errors += it })

    private class BrokenSink : EncodedFrameSink {
        override fun onVideoFormat(format: VideoFormat) = error("壊れた")

        override fun onAudioFormat(format: AudioFormat) = error("壊れた")

        override fun onFrame(frame: EncodedFrame) = error("壊れた")
    }

    @Test
    fun 形を渡してからキーフレームで始める() {
        val sink = LogSink()
        hub.add(sink)
        hub.onAudioFormat(audioFormat())
        hub.onFrame(audio(0))
        hub.onVideoFormat(videoFormat())
        hub.onFrame(video(5))
        hub.onFrame(video(10, key = true))
        hub.onFrame(audio(11))
        hub.onFrame(video(43))
        assertEquals(listOf("V1080", "A", "K10", "a11", "v43"), sink.log)
    }

    @Test
    fun 走っている途中で足した受け手はすぐにキーフレームを頼み次のキーから受け取る() {
        hub.onAudioFormat(audioFormat())
        hub.onVideoFormat(videoFormat())
        hub.onFrame(video(0, key = true))
        val late = LogSink()
        hub.add(late)
        assertEquals(1, requests)
        hub.onFrame(video(33))
        hub.onFrame(audio(40))
        hub.onFrame(video(66, key = true))
        assertEquals(listOf("V1080", "A", "K66"), late.log)
    }

    @Test
    fun 解像度が変わると新しい形のあと新しいキーフレームまで映像を渡さない() {
        val sink = LogSink()
        hub.add(sink)
        hub.onAudioFormat(audioFormat())
        hub.onVideoFormat(videoFormat())
        hub.onFrame(video(0, key = true))
        hub.onVideoFormat(videoFormat(720, 1280))
        hub.onFrame(video(33))
        hub.onFrame(audio(40))
        hub.onFrame(video(66, key = true))
        assertEquals(listOf("V1080", "A", "K0", "V720", "a40", "K66"), sink.log)
    }

    @Test
    fun 録画が例外を投げても配信には全部届く() {
        val good = LogSink()
        hub.add(BrokenSink())
        hub.add(good)
        hub.onAudioFormat(audioFormat())
        hub.onVideoFormat(videoFormat())
        hub.onFrame(video(0, key = true))
        hub.onFrame(video(33))
        assertEquals(listOf("V1080", "A", "K0", "v33"), good.log)
        assertEquals(3, errors.size)
    }

    @Test
    fun 配信を始め直すと前の回の形を引きずらない() {
        val sink = LogSink()
        hub.add(sink)
        hub.onAudioFormat(audioFormat())
        hub.onVideoFormat(videoFormat())
        hub.onFrame(video(0, key = true))
        hub.reset()
        hub.onFrame(video(33, key = true))
        hub.onVideoFormat(videoFormat(720, 1280))
        hub.onAudioFormat(audioFormat())
        hub.onFrame(video(0, key = true))
        assertEquals(listOf("V1080", "A", "K0", "V720", "A", "K0"), sink.log)
    }
}
