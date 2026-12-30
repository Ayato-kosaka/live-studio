package app.livecaster.media.audio

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** 端末の曲・効果音を、48kHz のステレオにしながら順に取り出す。 */
internal object AudioDecoder {
    fun interface Output {
        /** [frames] フレームぶんの左右交互の音。false を返すと、そこでやめる。 */
        fun write(stereo: FloatArray, frames: Int): Boolean
    }

    fun decode(context: Context, uri: Uri, output: Output) = decode(0, output) { setDataSource(context, uri, null) }

    fun decode(file: File, fromMs: Long = 0, output: Output) = decode(fromMs, output) { setDataSource(file.path) }

    /** @throws IOException 読めない・対応していない形。 */
    private fun decode(fromMs: Long, output: Output, setSource: MediaExtractor.() -> Unit) {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setSource()
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: throw IOException("音が入っていない")
            extractor.selectTrack(track)
            if (fromMs > 0) extractor.seekTo(fromMs * 1_000, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
            val format = extractor.getTrackFormat(track)
            val decoder = MediaCodec.createDecoderByType(checkNotNull(format.getString(MediaFormat.KEY_MIME)))
            codec = decoder
            decoder.configure(format, null, null, 0)
            decoder.start()
            pump(extractor, decoder, output)
        } catch (e: IllegalStateException) {
            throw IOException("音を読めない", e)
        } catch (e: IllegalArgumentException) {
            throw IOException("対応していない音の形", e)
        } catch (e: SecurityException) {
            // 曲を選び直すと、前の曲を読む許可が消えることがある。
            throw IOException("曲を読む許可が無い", e)
        } catch (e: RuntimeException) {
            // 壊れた入れ物では、機種ごとの読み手が約束に無い例外を投げる。呼ぶのは専用のスレッドなので、落ちるとアプリごと終わる。
            throw IOException("音を読めない", e)
        } finally {
            codec?.release()
            extractor.release()
        }
    }

    private fun pump(extractor: MediaExtractor, decoder: MediaCodec, output: Output) {
        val info = MediaCodec.BufferInfo()
        var resampler: Resampler? = null
        var channels = 2
        var isFloat = false
        var inputDone = false
        while (true) {
            if (!inputDone) {
                val index = decoder.dequeueInputBuffer(TIMEOUT_US)
                if (index >= 0) {
                    val size = extractor.readSampleData(checkNotNull(decoder.getInputBuffer(index)), 0)
                    if (size < 0) {
                        decoder.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputDone = true
                    } else {
                        decoder.queueInputBuffer(index, 0, size, extractor.sampleTime, 0)
                        extractor.advance()
                    }
                }
            }
            val index = decoder.dequeueOutputBuffer(info, TIMEOUT_US)
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                val out = decoder.outputFormat
                channels = out.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                isFloat = out.getInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT) ==
                    AudioFormat.ENCODING_PCM_FLOAT
                resampler = Resampler(out.getInteger(MediaFormat.KEY_SAMPLE_RATE), channels)
            }
            if (index < 0) continue
            val samples = toFloats(checkNotNull(decoder.getOutputBuffer(index)), info, isFloat)
            decoder.releaseOutputBuffer(index, false)
            if (samples.isNotEmpty()) {
                val stereo = (resampler ?: throw IOException("音の形が分からない")).process(samples, samples.size / channels)
                if (!output.write(stereo, stereo.size / 2)) return
            }
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
        }
    }

    private fun toFloats(buffer: ByteBuffer, info: MediaCodec.BufferInfo, isFloat: Boolean): FloatArray {
        buffer.position(info.offset).limit(info.offset + info.size)
        val data = buffer.slice().order(ByteOrder.nativeOrder())
        return if (isFloat) {
            FloatArray(info.size / 4).also { data.asFloatBuffer().get(it) }
        } else {
            val shorts = data.asShortBuffer()
            FloatArray(info.size / 2) { shorts.get(it) / 32_768f }
        }
    }

    private const val TIMEOUT_US = 5_000L
}
