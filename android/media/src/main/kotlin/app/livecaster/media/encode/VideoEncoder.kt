package app.livecaster.media.encode

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecInfo.CodecProfileLevel
import android.media.MediaFormat
import android.os.Bundle
import android.os.Handler
import android.util.Log
import android.view.Surface
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat
import java.io.IOException

internal data class VideoSpec(
    val width: Int,
    val height: Int,
    val fps: Int,
    val bitrateKbps: Int,
    val keyFrameIntervalSec: Int,
    val codec: VideoCodec = VideoCodec.H264,
)

internal val VideoCodec.mime: String
    get() = when (this) {
        VideoCodec.H264 -> MediaFormat.MIMETYPE_VIDEO_AVC
        VideoCodec.HEVC -> MediaFormat.MIMETYPE_VIDEO_HEVC
    }

/**
 * H.264 か HEVC のハードウェア符号化1本。画は [surface] に GPU で描いて渡し、CPU を通さない。
 * 出来たものは [handler] のスレッドで [Listener] に渡す。
 */
internal class VideoEncoder(
    private val spec: VideoSpec,
    private val handler: Handler,
    private val listener: Listener,
) {
    interface Listener {
        fun onFormat(encoder: VideoEncoder, format: VideoFormat)

        fun onFrame(encoder: VideoEncoder, frame: EncodedFrame)

        /** [finish] のあと、残りを出し終えた。 */
        fun onFinished(encoder: VideoEncoder)

        fun onError(encoder: VideoEncoder)
    }

    val width get() = spec.width
    val height get() = spec.height
    val surface: Surface

    private val codec: MediaCodec

    @Volatile
    private var bitrateKbps = spec.bitrateKbps

    @Volatile
    private var released = false

    /** 受け手に渡した SPS・PPS。 */
    private var announced: AnnexB.ParameterSets? = null

    init {
        val opened = open()
        codec = opened.first
        surface = opened.second
    }

    /** 望む設定から順に試す。CBR や望んだ形（プロファイル）を受け付けない機種でも、配信できる形で開く。 */
    private fun open(): Pair<MediaCodec, Surface> {
        var failure: Exception? = null
        for (attempt in Attempt.entries) {
            val codec = try {
                MediaCodec.createEncoderByType(spec.codec.mime)
            } catch (e: Exception) {
                // ほかのアプリが使い切っている・メディアのサービスが立ち上がり直している。
                Log.w(TAG, "符号化器を作れない", e)
                failure = e
                continue
            }
            var input: Surface? = null
            try {
                codec.setCallback(Callback(), handler)
                codec.configure(format(attempt), null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                input = codec.createInputSurface()
                codec.start()
                return codec to input
            } catch (e: Exception) {
                Log.w(TAG, "符号化器の設定 $attempt を使えない", e)
                failure = e
                input?.release()
                codec.release()
            }
        }
        throw IOException("${spec.codec} の符号化器を開けない", failure)
    }

    private enum class Attempt { PROFILE_CBR, CBR, PLAIN }

    private fun format(attempt: Attempt) =
        MediaFormat.createVideoFormat(spec.codec.mime, spec.width, spec.height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, spec.bitrateKbps * 1_000)
            setInteger(MediaFormat.KEY_FRAME_RATE, spec.fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, spec.keyFrameIntervalSec)
            if (attempt == Attempt.PLAIN) return@apply
            setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
            setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
            setInteger(MediaFormat.KEY_PRIORITY, 0)
            setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
            setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
            setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
            if (attempt == Attempt.PROFILE_CBR) {
                when (spec.codec) {
                    VideoCodec.H264 -> {
                        setInteger(MediaFormat.KEY_PROFILE, CodecProfileLevel.AVCProfileHigh)
                        setInteger(MediaFormat.KEY_LEVEL, levelFor(spec))
                    }
                    // 10ビットで出す機種があるので、8ビットだけを名指しする。段は符号化器に決めさせる。
                    VideoCodec.HEVC -> setInteger(MediaFormat.KEY_PROFILE, CodecProfileLevel.HEVCProfileMain)
                }
            }
        }

    private fun levelFor(spec: VideoSpec): Int {
        val pixelsPerSec = spec.width.toLong() * spec.height * spec.fps
        return when {
            pixelsPerSec > 2560L * 1440 * 30 -> CodecProfileLevel.AVCLevel51
            pixelsPerSec > 1920L * 1088 * 60 || spec.width * spec.height > 1920 * 1088 -> CodecProfileLevel.AVCLevel5
            pixelsPerSec > 1920L * 1088 * 30 -> CodecProfileLevel.AVCLevel42
            pixelsPerSec > 1280L * 720 * 60 -> CodecProfileLevel.AVCLevel4
            else -> CodecProfileLevel.AVCLevel32
        }
    }

    /** 止めずにビットレートを変える。 */
    fun setBitrate(kbps: Int) {
        if (kbps == bitrateKbps) return
        bitrateKbps = kbps
        setParameter(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, kbps * 1_000)
    }

    fun requestKeyFrame() = setParameter(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)

    private fun setParameter(key: String, value: Int) {
        if (released) return
        try {
            codec.setParameters(Bundle().apply { putInt(key, value) })
        } catch (e: IllegalStateException) {
            // 壊れた符号化器。onError が別に届くので、ここでは落とさない。
            Log.w(TAG, "$key を設定できない", e)
        }
    }

    /** もう描かない。残りを出し終えたら [Listener.onFinished]。 */
    fun finish() {
        try {
            codec.signalEndOfInputStream()
        } catch (e: IllegalStateException) {
            Log.w(TAG, "終わりを知らせられない", e)
            handler.post { listener.onFinished(this) }
        }
    }

    fun release() {
        if (released) return
        released = true
        try {
            codec.stop()
        } catch (e: IllegalStateException) {
            Log.w(TAG, "止められない", e)
        }
        codec.release()
        surface.release()
    }

    private inner class Callback : MediaCodec.Callback() {
        override fun onInputBufferAvailable(codec: MediaCodec, index: Int) = Unit

        override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) {
            val sets = AnnexB.parameterSets(spec.codec, format.bytes("csd-0"), format.bytes("csd-1"), format.bytes("csd-2"))
            if (sets == null) {
                Log.e(TAG, "SPS・PPS が無い")
                listener.onError(this@VideoEncoder)
                return
            }
            // 色の情報などだけを変えて2度知らせる機種がある。形が同じなら、受け手を始め直させない。
            if (announced?.sameAs(sets) == true) return
            announced = sets
            listener.onFormat(
                this@VideoEncoder,
                VideoFormat(spec.width, spec.height, spec.fps, bitrateKbps, sets.sps, sets.pps, spec.codec, sets.vps),
            )
        }

        override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
            if (released) return
            val frame = try {
                val isConfig = info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0
                val buffer = codec.getOutputBuffer(index)
                val data = if (isConfig || info.size == 0 || buffer == null) {
                    null
                } else {
                    buffer.position(info.offset).limit(info.offset + info.size)
                    AnnexB.normalize(spec.codec, ByteArray(info.size).also(buffer::get))
                }
                codec.releaseOutputBuffer(index, false)
                data?.let {
                    EncodedFrame(
                        EncodedFrame.Kind.VIDEO,
                        it,
                        info.presentationTimeUs,
                        info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0,
                    )
                }
            } catch (e: IllegalStateException) {
                // release と行き違った。
                if (!released) Log.w(TAG, "出来たものを取り出せない", e)
                return
            }
            if (frame != null) listener.onFrame(this@VideoEncoder, frame)
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) listener.onFinished(this@VideoEncoder)
        }

        override fun onError(codec: MediaCodec, e: MediaCodec.CodecException) {
            Log.e(TAG, "符号化器の失敗", e)
            if (!released) listener.onError(this@VideoEncoder)
        }
    }

    private companion object {
        const val TAG = "VideoEncoder"

        fun MediaFormat.bytes(key: String): ByteArray? =
            getByteBuffer(key)?.duplicate()?.let { b -> ByteArray(b.remaining()).also(b::get) }
    }
}
