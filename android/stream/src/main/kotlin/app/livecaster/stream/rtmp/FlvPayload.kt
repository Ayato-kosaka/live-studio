package app.livecaster.stream.rtmp

import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat

/**
 * RTMP の映像・音・メタデータの中身。H.264 は昔からの形、HEVC は enhanced RTMP の形（方式を4文字で書く）で書く。
 * どれも [out] の後ろに足す。
 */
internal class FlvPayload(private val out: ByteSink) {
    fun metadata(video: VideoFormat?, audio: AudioFormat?) {
        val values = LinkedHashMap<String, Any?>()
        if (video != null) {
            values["width"] = video.width
            values["height"] = video.height
            values["framerate"] = video.fps
            values["videodatarate"] = video.bitrateKbps
            values["videocodecid"] = if (video.codec == VideoCodec.HEVC) FOURCC_HEVC else AVC
        }
        if (audio != null) {
            values["audiocodecid"] = AAC
            values["audiodatarate"] = audio.bitrateKbps
            values["audiosamplerate"] = audio.sampleRate
            values["audiosamplesize"] = 16
            values["stereo"] = audio.channels == 2
        }
        values["encoder"] = "LiveCaster"
        AmfWriter(out).value("@setDataFrame").value("onMetaData").ecmaArray(values)
    }

    fun videoHeader(format: VideoFormat) {
        when (format.codec) {
            VideoCodec.H264 -> {
                out.u8((KEY shl 4) or AVC).u8(0).u24(0)
                avcConfiguration(format)
            }
            VideoCodec.HEVC -> {
                out.u8(ENHANCED or (KEY shl 4) or SEQUENCE_START).u32(FOURCC_HEVC)
                hevcConfiguration(format)
            }
        }
    }

    fun audioHeader(format: AudioFormat) {
        out.u8(AAC_TAG).u8(0).bytes(format.asc)
    }

    /** 絵が1つも入っていなければ false。何も送らない。 */
    fun video(frame: EncodedFrame, codec: VideoCodec): Boolean {
        val type = if (frame.isKeyFrame) KEY else INTER
        when (codec) {
            VideoCodec.H264 -> out.u8((type shl 4) or AVC).u8(1).u24(0)
            VideoCodec.HEVC -> out.u8(ENHANCED or (type shl 4) or CODED_FRAMES_X).u32(FOURCC_HEVC)
        }
        var found = false
        Nal.forEachPicture(frame.data, codec) { from, to ->
            found = true
            out.u32((to - from).toLong()).bytes(frame.data, from, to)
        }
        return found
    }

    fun audio(frame: EncodedFrame) {
        out.u8(AAC_TAG).u8(1).bytes(frame.data)
    }

    /** AVCDecoderConfigurationRecord（ISO/IEC 14496-15）。 */
    private fun avcConfiguration(format: VideoFormat) {
        val sps = format.sps
        out.u8(1).bytes(sps, 1, 4).u8(0xFF)
        out.u8(0xE1).u16(sps.size).bytes(sps)
        out.u8(1).u16(format.pps.size).bytes(format.pps)
        val profile = sps[1].toInt() and 0xFF
        if (profile in HIGH_PROFILES) {
            // 色の間引きと深さ。受け手は SPS からも読めるので、こちらで読めなければ書かずに送る。
            val color = runCatching {
                val bits = SpsBits(sps, skipBytes = 4)
                bits.ue()
                val chroma = bits.ue()
                if (chroma == 3) bits.skip(1)
                Triple(chroma, bits.ue(), bits.ue())
            }.getOrNull() ?: return
            out.u8(0xFC or color.first).u8(0xF8 or color.second).u8(0xF8 or color.third).u8(0)
        }
    }

    /** HEVCDecoderConfigurationRecord（ISO/IEC 14496-15）。 */
    private fun hevcConfiguration(format: VideoFormat) {
        val bits = SpsBits(format.sps, skipBytes = 2)
        bits.skip(4)
        val maxSubLayers = bits.bits(3)
        val nested = bits.bits(1)
        out.u8(1)
        repeat(PROFILE_TIER_LEVEL_BYTES) { out.u8(bits.bits(8)) }
        if (maxSubLayers > 0) {
            val present = List(maxSubLayers) { bits.bits(1) to bits.bits(1) }
            bits.skip(2 * (8 - maxSubLayers))
            for ((profile, level) in present) bits.skip(88 * profile + 8 * level)
        }
        bits.ue()
        val chroma = bits.ue()
        if (chroma == 3) bits.skip(1)
        repeat(2) { bits.ue() }
        if (bits.bits(1) == 1) repeat(4) { bits.ue() }
        val lumaDepth = bits.ue()
        val chromaDepth = bits.ue()

        out.u16(0xF000).u8(0xFC).u8(0xFC or chroma).u8(0xF8 or lumaDepth).u8(0xF8 or chromaDepth)
        out.u16(0).u8(((maxSubLayers + 1) shl 3) or (nested shl 2) or 3)
        val sets = listOf(requireNotNull(format.vps), format.sps, format.pps)
        out.u8(sets.size)
        for (nal in sets) {
            out.u8(0x80 or ((nal[0].toInt() ushr 1) and 0x3F)).u16(1).u16(nal.size).bytes(nal)
        }
    }

    companion object {
        /** 4文字の方式名 `hvc1` を数にしたもの。 */
        const val FOURCC_HEVC = 0x68766331L
        private const val KEY = 1
        private const val INTER = 2
        private const val AVC = 7
        private const val AAC = 10

        /** AAC の印。標本化と声道の欄は、AAC では中身の側が正なので決まった値を入れる。 */
        private const val AAC_TAG = 0xAF
        private const val ENHANCED = 0x80
        private const val SEQUENCE_START = 0
        private const val CODED_FRAMES_X = 3
        private const val PROFILE_TIER_LEVEL_BYTES = 12
        private val HIGH_PROFILES = setOf(100, 110, 122, 244)
    }
}
