package app.livecaster.media.record

import android.media.MediaCodec
import android.media.MediaFormat
import android.media.MediaMuxer
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.media.encode.mime
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer

/** 録画の1本。録画のスレッドだけから使う。 */
internal interface PartWriter {
    /** [ptsUs] は、この1本の頭を 0 とする時刻。 @throws IOException 書けない。 */
    fun write(frame: EncodedFrame, ptsUs: Long)

    /** 再生できる形で閉じる。 @throws IOException 閉じられず、再生できない。 */
    fun finish()


    fun interface Factory {
        fun open(file: File, video: VideoFormat, audio: AudioFormat): PartWriter
    }
}

/** 符号化済みのデータを、そのまま MP4 に詰める。符号化し直さない（仕様2章）。 */
internal class Mp4PartWriter(file: File, video: VideoFormat, audio: AudioFormat) : PartWriter {
    private val muxer = MediaMuxer(file.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
    private val videoTrack: Int
    private val audioTrack: Int
    private val info = MediaCodec.BufferInfo()

    init {
        try {
            videoTrack = muxer.addTrack(
                MediaFormat.createVideoFormat(video.codec.mime, video.width, video.height).apply {
                    setInteger(MediaFormat.KEY_FRAME_RATE, video.fps)
                    when (video.codec) {
                        VideoCodec.H264 -> {
                            setByteBuffer("csd-0", ByteBuffer.wrap(START_CODE + video.sps))
                            setByteBuffer("csd-1", ByteBuffer.wrap(START_CODE + video.pps))
                        }
                        // HEVC は3つを1つにまとめて渡す決まり。
                        VideoCodec.HEVC -> {
                            val sets = listOf(checkNotNull(video.vps), video.sps, video.pps)
                            setByteBuffer("csd-0", ByteBuffer.wrap(sets.fold(ByteArray(0)) { all, nal -> all + START_CODE + nal }))
                        }
                    }
                    setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
                    setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
                    setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
                },
            )
            audioTrack = muxer.addTrack(
                MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, audio.sampleRate, audio.channels).apply {
                    setInteger(MediaFormat.KEY_BIT_RATE, audio.bitrateKbps * 1_000)
                    setByteBuffer("csd-0", ByteBuffer.wrap(audio.asc))
                },
            )
            muxer.start()
        } catch (e: IllegalStateException) {
            muxer.release()
            throw IOException("録画を始められない", e)
        } catch (e: IllegalArgumentException) {
            muxer.release()
            throw IOException("録画の形が正しくない", e)
        }
    }

    override fun write(frame: EncodedFrame, ptsUs: Long) {
        val track = if (frame.kind == EncodedFrame.Kind.VIDEO) videoTrack else audioTrack
        info.set(0, frame.data.size, ptsUs, if (frame.isKeyFrame) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
        try {
            muxer.writeSampleData(track, ByteBuffer.wrap(frame.data), info)
        } catch (e: IllegalStateException) {
            throw IOException("録画に書けない", e)
        } catch (e: IllegalArgumentException) {
            throw IOException("録画に書けない", e)
        }
    }

    override fun finish() {
        try {
            muxer.stop()
        } catch (e: IllegalStateException) {
            throw IOException("録画を閉じられない", e)
        } finally {
            muxer.release()
        }
    }


    private companion object {
        val START_CODE = byteArrayOf(0, 0, 0, 1)
    }
}
