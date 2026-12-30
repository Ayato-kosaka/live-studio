import Foundation
import LiveCore

/// RTMP の映像・音・メタデータの中身。H.264 は昔からの形、HEVC は enhanced RTMP の形（方式を4文字で書く）で書く。
enum FlvPayload {
    /// 4文字の方式名 `hvc1` を数にしたもの。
    static let fourccHevc: Int64 = 0x6876_6331
    static let key = 1
    static let inter = 2
    static let avc = 7
    static let aac = 10

    /// AAC の印。標本化と声道の欄は、AAC では中身の側が正なので決まった値を入れる。
    static let aacTag = 0xAF
    static let enhanced = 0x80
    static let sequenceStart = 0
    static let codedFramesX = 3
    private static let profileTierLevelBytes = 12
    private static let highProfiles: Set<UInt8> = [100, 110, 122, 244]

    static func metadata(_ video: VideoFormat?, _ audio: AudioFormat?, into out: inout ByteSink) {
        var values = AmfValue.KeyValuePairs()
        if let video {
            values.add("width", .number(Double(video.width)))
            values.add("height", .number(Double(video.height)))
            values.add("framerate", .number(Double(video.fps)))
            values.add("videodatarate", .number(Double(video.bitrateKbps)))
            values.add("videocodecid", .number(Double(video.codec == .hevc ? fourccHevc : Int64(avc))))
        }
        if let audio {
            values.add("audiocodecid", .number(Double(aac)))
            values.add("audiodatarate", .number(Double(audio.bitrateKbps)))
            values.add("audiosamplerate", .number(Double(audio.sampleRate)))
            values.add("audiosamplesize", 16)
            values.add("stereo", .bool(audio.channels == 2))
        }
        values.add("encoder", "LiveCaster")
        out.amf("@setDataFrame")
        out.amf("onMetaData")
        out.amf(.ecmaArray(values))
    }

    static func videoHeader(_ format: VideoFormat, into out: inout ByteSink) throws {
        switch format.codec {
        case .h264:
            out.u8(key << 4 | avc)
            out.u8(0)
            out.u24(0)
            avcConfiguration(format, into: &out)
        case .hevc:
            out.u8(enhanced | key << 4 | sequenceStart)
            out.u32(fourccHevc)
            try hevcConfiguration(format, into: &out)
        }
    }

    static func audioHeader(_ format: AudioFormat, into out: inout ByteSink) {
        out.u8(aacTag)
        out.u8(0)
        out.append(format.asc)
    }

    /// 絵が1つも入っていなければ false。何も送らない。
    static func video(_ frame: EncodedFrame, codec: VideoCodec, into out: inout ByteSink) -> Bool {
        let type = frame.isKeyFrame ? key : inter
        switch codec {
        case .h264:
            out.u8(type << 4 | avc)
            out.u8(1)
            out.u24(0)
        case .hevc:
            out.u8(enhanced | type << 4 | codedFramesX)
            out.u32(fourccHevc)
        }
        var found = false
        frame.data.withUnsafeBytes { data in
            Nal.forEachPicture(data, codec: codec) { range in
                found = true
                out.u32(Int64(range.count))
                out.append(UnsafeRawBufferPointer(rebasing: data[range]))
            }
        }
        return found
    }

    static func audio(_ frame: EncodedFrame, into out: inout ByteSink) {
        out.u8(aacTag)
        out.u8(1)
        out.append(frame.data)
    }

    /// AVCDecoderConfigurationRecord（ISO/IEC 14496-15）。
    static func avcConfiguration(_ format: VideoFormat, into out: inout ByteSink) {
        let sps = [UInt8](format.sps)
        out.u8(1)
        out.append(sps[1..<4])
        out.u8(0xFF)
        out.u8(0xE1)
        out.u16(sps.count)
        out.append(sps)
        out.u8(1)
        out.u16(format.pps.count)
        out.append(format.pps)
        guard highProfiles.contains(sps[1]) else { return }
        // 色の間引きと深さ。受け手は SPS からも読めるので、こちらで読めなければ書かずに送る。
        var bits = SpsBits(sps, skipBytes: 4)
        guard (try? bits.ue()) != nil, let chroma = try? bits.ue() else { return }
        if chroma == 3 { bits.skip(1) }
        guard let luma = try? bits.ue(), let depth = try? bits.ue() else { return }
        out.u8(0xFC | chroma)
        out.u8(0xF8 | luma)
        out.u8(0xF8 | depth)
        out.u8(0)
    }

    /// HEVCDecoderConfigurationRecord（ISO/IEC 14496-15）。
    static func hevcConfiguration(_ format: VideoFormat, into out: inout ByteSink) throws {
        guard let vps = format.vps else { throw ProtocolError("vps") }
        var bits = SpsBits(format.sps, skipBytes: 2)
        bits.skip(4)
        let maxSubLayers = try bits.bits(3)
        let nested = try bits.bits(1)
        out.u8(1)
        for _ in 0..<profileTierLevelBytes { out.u8(try bits.bits(8)) }
        if maxSubLayers > 0 {
            let present = try (0..<maxSubLayers).map { _ in (try bits.bits(1), try bits.bits(1)) }
            bits.skip(2 * (8 - maxSubLayers))
            for (profile, level) in present { bits.skip(88 * profile + 8 * level) }
        }
        _ = try bits.ue()
        let chroma = try bits.ue()
        if chroma == 3 { bits.skip(1) }
        for _ in 0..<2 { _ = try bits.ue() }
        if try bits.flag() {
            for _ in 0..<4 { _ = try bits.ue() }
        }
        let lumaDepth = try bits.ue()
        let chromaDepth = try bits.ue()

        out.u16(0xF000)
        out.u8(0xFC)
        out.u8(0xFC | chroma)
        out.u8(0xF8 | lumaDepth)
        out.u8(0xF8 | chromaDepth)
        out.u16(0)
        out.u8((maxSubLayers + 1) << 3 | nested << 2 | 3)
        let sets = [vps, format.sps, format.pps]
        out.u8(sets.count)
        for nal in sets {
            out.u8(0x80 | Int(nal[nal.startIndex] >> 1 & 0x3F))
            out.u16(1)
            out.u16(nal.count)
            out.append(nal)
        }
    }
}
