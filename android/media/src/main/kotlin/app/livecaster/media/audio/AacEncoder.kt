package app.livecaster.media.audio

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import java.io.IOException
import java.nio.ByteOrder

/** AAC-LC の符号化。音のスレッドだけから使う。 */
internal class AacEncoder(
    private val bitrateKbps: Int,
    private val onFormat: (AudioFormat) -> Unit,
    private val onFrame: (EncodedFrame) -> Unit,
) : AutoCloseable {
    private val info = MediaCodec.BufferInfo()
    private val codec: MediaCodec = try {
        MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
    } catch (e: IllegalArgumentException) {
        throw IOException("AAC の符号化器が無い", e)
    }
    private var lastPtsUs = -1L

    init {
        val format = MediaFormat.createAudioFormat(
            MediaFormat.MIMETYPE_AUDIO_AAC,
            AudioSpec.SAMPLE_RATE,
            AudioSpec.CHANNELS,
        ).apply {
            setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            setInteger(MediaFormat.KEY_BIT_RATE, bitrateKbps * 1_000)
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, AudioSpec.BLOCK * AudioSpec.CHANNELS * 2)
        }
        try {
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            codec.start()
        } catch (e: IllegalStateException) {
            codec.release()
            throw IOException("AAC の符号化器を始められない", e)
        } catch (e: IllegalArgumentException) {
            codec.release()
            throw IOException("AAC の設定を受け付けない", e)
        }
    }

    /** 1ブロック渡し、出来ている分を取り出す。 @throws IOException 符号化器が壊れた。作り直す。 */
    fun encode(pcm: ShortArray, ptsUs: Long) {
        try {
            val index = codec.dequeueInputBuffer(INPUT_TIMEOUT_US)
            if (index < 0) throw IOException("AAC の符号化器が詰まった")
            val buffer = checkNotNull(codec.getInputBuffer(index)).order(ByteOrder.nativeOrder())
            buffer.clear()
            buffer.asShortBuffer().put(pcm)
            codec.queueInputBuffer(index, 0, pcm.size * 2, ptsUs, 0)
            drain()
        } catch (e: IllegalStateException) {
            throw IOException("AAC の符号化器が壊れた", e)
        }
    }

    private fun drain() {
        while (true) {
            val index = codec.dequeueOutputBuffer(info, 0)
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                val asc = checkNotNull(codec.outputFormat.getByteBuffer("csd-0")) { "AudioSpecificConfig が無い" }
                val bytes = asc.duplicate().let { b -> ByteArray(b.remaining()).also(b::get) }
                onFormat(AudioFormat(AudioSpec.SAMPLE_RATE, AudioSpec.CHANNELS, bitrateKbps, bytes))
                continue
            }
            if (index < 0) return
            val isConfig = info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0
            // 符号化器の先読みのぶん、最初のコマの時刻が負になる機種がある。
            if (!isConfig && info.size > 0 && info.presentationTimeUs >= 0 && info.presentationTimeUs > lastPtsUs) {
                lastPtsUs = info.presentationTimeUs
                val buffer = checkNotNull(codec.getOutputBuffer(index))
                buffer.position(info.offset).limit(info.offset + info.size)
                val data = ByteArray(info.size).also(buffer::get)
                onFrame(EncodedFrame(EncodedFrame.Kind.AUDIO, data, lastPtsUs, isKeyFrame = true))
            }
            codec.releaseOutputBuffer(index, false)
        }
    }

    override fun close() {
        try {
            codec.stop()
        } catch (_: IllegalStateException) {
            // 既に壊れている。release で片づく。
        }
        codec.release()
    }

    private companion object {
        const val INPUT_TIMEOUT_US = 500_000L
    }
}
