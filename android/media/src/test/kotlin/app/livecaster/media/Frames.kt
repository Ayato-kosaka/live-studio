package app.livecaster.media

import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.encoded.VideoFormat

internal fun videoFormat(width: Int = 1080, height: Int = 1920) =
    VideoFormat(width, height, 30, 6_000, byteArrayOf(0x67, 1, 2, 3), byteArrayOf(0x68, 1))

internal fun audioFormat() = AudioFormat(asc = byteArrayOf(0x11, 0x90.toByte()))

internal fun video(ms: Long, key: Boolean = false, size: Int = 100) =
    EncodedFrame(EncodedFrame.Kind.VIDEO, ByteArray(size), ms * 1_000, key)

internal fun audio(ms: Long, size: Int = 10) = EncodedFrame(EncodedFrame.Kind.AUDIO, ByteArray(size), ms * 1_000, true)

/** 届いた順に短い言葉で覚える受け手。 */
internal class LogSink : EncodedFrameSink {
    val log = ArrayList<String>()

    override fun onVideoFormat(format: VideoFormat) {
        log += "V${format.width}"
    }

    override fun onAudioFormat(format: AudioFormat) {
        log += "A"
    }

    override fun onFrame(frame: EncodedFrame) {
        val kind = if (frame.kind == EncodedFrame.Kind.AUDIO) "a" else if (frame.isKeyFrame) "K" else "v"
        log += "$kind${frame.ptsUs / 1_000}"
    }
}
