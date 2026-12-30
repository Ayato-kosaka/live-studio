package app.livecaster.media.encode

import android.media.MediaCodecInfo
import android.media.MediaCodecList
import app.livecaster.core.control.Resolution
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.media.EngineCapabilities
import app.livecaster.media.VideoMode

/** 端末の符号化器で選べる組み合わせ（F-27）。GPU や CPU で代わりに計算する符号化器は、熱がひどいので数えない。 */
internal object EncoderCatalog {
    val FPS = listOf(30, 60)

    fun read(): Set<VideoMode> = modes { codec, resolution, fps ->
        encoders.getValue(codec).any { it.canDo(codec, resolution, fps) }
    }

    /** ふつうの組み合わせ（H.264・30コマ・1080p まで）は、申告に無くても試せるように、必ず入れる。 */
    fun modes(canDo: (VideoCodec, Resolution, Int) -> Boolean): Set<VideoMode> {
        val found = LinkedHashSet(EngineCapabilities.BASIC_VIDEO_MODES)
        for (codec in VideoCodec.entries) for (resolution in Resolution.entries) for (fps in FPS) {
            if (canDo(codec, resolution, fps)) found += VideoMode(codec, resolution, fps)
        }
        return found
    }

    private val encoders: Map<VideoCodec, List<MediaCodecInfo>> by lazy {
        val all = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { it.isEncoder && it.isHardwareAccelerated }
        VideoCodec.entries.associateWith { codec -> all.filter { info -> info.supportedTypes.any { it.equals(codec.mime, ignoreCase = true) } } }
    }

    private fun MediaCodecInfo.canDo(codec: VideoCodec, resolution: Resolution, fps: Int): Boolean = try {
        val video = getCapabilitiesForType(codec.mime).videoCapabilities
        // 横向きの形だけを申告する機種がある。縦に使えない機種では、始めるときに下げて開き直す。
        video != null &&
            (
                video.areSizeAndRateSupported(resolution.longSide, resolution.shortSide, fps.toDouble()) ||
                    video.areSizeAndRateSupported(resolution.shortSide, resolution.longSide, fps.toDouble())
            )
    } catch (_: IllegalArgumentException) {
        false
    }
}
