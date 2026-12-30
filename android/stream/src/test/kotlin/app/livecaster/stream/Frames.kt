package app.livecaster.stream

import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoFormat

/** 中身に意味の無いフレーム。順番・時刻・捨て方だけを見る試験に使う。 */
internal fun videoFrame(ms: Long, key: Boolean = false, size: Int = 100) = EncodedFrame(
    EncodedFrame.Kind.VIDEO,
    byteArrayOf(0, 0, 0, 1, if (key) 0x65 else 0x41) + ByteArray(size) { 0x55 },
    ms * 1_000,
    key,
)

internal fun audioFrame(ms: Long, size: Int = 20) =
    EncodedFrame(EncodedFrame.Kind.AUDIO, ByteArray(size) { 0x11 }, ms * 1_000, isKeyFrame = true)

internal fun videoFormat(width: Int = 1920, height: Int = 1080) =
    VideoFormat(width, height, 30, 6_000, byteArrayOf(0x67, 0x42, 0, 0x1f), byteArrayOf(0x68, 1))

internal fun audioFormat() = AudioFormat(asc = byteArrayOf(0x11, 0x90.toByte()))
