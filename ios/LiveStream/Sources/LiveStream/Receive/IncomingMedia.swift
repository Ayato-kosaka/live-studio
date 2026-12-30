import Foundation
import LiveCore

public enum ReceiveProblem: String, Sendable, CaseIterable {
    /// H.264 ではない。
    case codec = "CODEC"
    /// 1080p より大きい。
    case tooLarge = "TOO_LARGE"
}

/// 受け取れない映像。
struct UnsupportedMedia: Error, Equatable {
    let problem: ReceiveProblem
}

/// 受ける相手。
public enum ReceiveSource: Sendable {
    /// 同じ回線の別の機器（F-17）。H.264 の 1080p まで。
    case externalCamera
    /// この端末の、画面を撮る拡張（F-20）。配信と同じ形で届くので、HEVC と 1440p も受ける。
    case ownScreen
}

/// RTMP の映像と音の中身を、アプリの中の形（H.264 は Annex B・AAC はそのまま）に戻す。
/// 届いたものは信用せず、長さを確かめる。読めない1コマは捨てて続ける。
struct IncomingMedia {
    enum Output: Sendable {
        case videoFormat(VideoFormat)
        case audioFormat(AudioFormat)
        case frame(EncodedFrame)
    }

    private static let key = 1
    private static let maxLongSide = 1_920
    private static let maxShortSide = 1_088
    private static let sampleRates = [96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000, 12_000, 11_025, 8_000]

    private let source: ReceiveSource
    private var codec = VideoCodec.h264
    private var baseMs: Int64?
    private var nalLengthBytes = 0
    private var hasAudio = false
    private var declaredFps = 30
    private var declaredKbps = 4_000
    private var declaredSize: (width: Int, height: Int)?

    init(_ source: ReceiveSource = .externalCamera) { self.source = source }

    /// 送り手の申告。無くても受けられる。
    mutating func metadata(_ values: AmfValue) {
        func read(_ name: String, _ range: ClosedRange<Double>) -> Int? {
            values[name]?.number.flatMap { range.contains($0) ? Int($0) : nil }
        }
        declaredFps = read("framerate", 1...240) ?? 30
        declaredKbps = read("videodatarate", 1...200_000) ?? 4_000
        if let width = read("width", 2...4_096), let height = read("height", 2...4_096) { declaredSize = (width, height) }
    }

    mutating func video(_ data: [UInt8], timestampMs: Int64) throws -> Output? {
        guard let head = data.first else { return nil }
        // 上の1ビットが立っているのは、方式を4文字で書く新しい形（HEVC・AV1）。
        if source == .ownScreen, head & 0x80 != 0 { return try hevc(data, timestampMs: timestampMs) }
        guard head & 0x80 == 0, head & 0x0F == UInt8(FlvPayload.avc) else { throw UnsupportedMedia(problem: .codec) }
        guard data.count >= 5 else { return nil }
        if data[1] == 0 {
            codec = .h264
            return .videoFormat(try avcConfiguration(data))
        }
        guard data[1] == 1, nalLengthBytes > 0, let picture = annexB(data, from: 5) else { return nil }
        let offset = Int64(Int32(bitPattern: UInt32(data[2]) << 24 | UInt32(data[3]) << 16 | UInt32(data[4]) << 8) >> 8)
        let frame = try? EncodedFrame(
            kind: .video, data: picture, ptsUs: timeUs(timestampMs + offset), isKeyFrame: Int(head >> 4) == Self.key, dtsUs: timeUs(timestampMs)
        )
        return frame.map(Output.frame)
    }

    /// enhanced RTMP の形の HEVC。自分の拡張が送るもの（並べ替えの無いコマ）だけを読む。
    private mutating func hevc(_ data: [UInt8], timestampMs: Int64) throws -> Output? {
        let bad = UnsupportedMedia(problem: .codec)
        guard data.count > 5, data[1..<5].reduce(Int64(0), { $0 << 8 | Int64($1) }) == FlvPayload.fourccHevc else { throw bad }
        switch Int(data[0] & 0x0F) {
        case FlvPayload.sequenceStart:
            codec = .hevc
            return .videoFormat(try hevcConfiguration(Array(data[5...])))
        case FlvPayload.codedFramesX:
            guard codec == .hevc, nalLengthBytes > 0, let picture = annexB(data, from: 5) else { return nil }
            return (try? EncodedFrame(
                kind: .video, data: picture, ptsUs: timeUs(timestampMs), isKeyFrame: Int(data[0] >> 4 & 7) == Self.key
            )).map(Output.frame)
        default: return nil
        }
    }

    mutating func audio(_ data: [UInt8], timestampMs: Int64) -> Output? {
        // AAC でない音は捨てて、映像だけを使う。
        guard data.count >= 3, Int(data[0] >> 4) == FlvPayload.aac else { return nil }
        let body = Data(data[2...])
        if data[1] == 0 {
            let format = Self.audioFormat(body)
            hasAudio = format != nil
            return format.map(Output.audioFormat)
        }
        guard hasAudio else { return nil }
        return (try? EncodedFrame(kind: .audio, data: body, ptsUs: timeUs(timestampMs), isKeyFrame: true)).map(Output.frame)
    }

    private mutating func timeUs(_ timestampMs: Int64) -> Int64 {
        let base = baseMs ?? timestampMs
        baseMs = base
        return max(0, timestampMs - base) * 1_000
    }

    /// AVCDecoderConfigurationRecord（ISO/IEC 14496-15）。使うのは最初の SPS と PPS。
    private mutating func avcConfiguration(_ data: [UInt8]) throws -> VideoFormat {
        let bad = UnsupportedMedia(problem: .codec)
        func u16(_ at: Int) throws -> Int {
            guard at + 2 <= data.count else { throw bad }
            return Int(data[at]) << 8 | Int(data[at + 1])
        }
        guard data.count > 13 else { throw bad }
        let lengthBytes = Int(data[9] & 3) + 1
        let spsEnd = 13 + (try u16(11))
        guard lengthBytes != 3, data[10] & 0x1F > 0, spsEnd < data.count, data[spsEnd] > 0 else { throw bad }
        let ppsEnd = spsEnd + 3 + (try u16(spsEnd + 1))
        guard ppsEnd <= data.count else { throw bad }
        let sps = Array(data[13..<spsEnd])
        guard let size = try? SpsSize.of(sps) else { throw bad }
        guard source == .ownScreen || (max(size.width, size.height) <= Self.maxLongSide && min(size.width, size.height) <= Self.maxShortSide) else {
            throw UnsupportedMedia(problem: .tooLarge)
        }
        let format = try? VideoFormat(
            width: size.width, height: size.height, fps: declaredFps, bitrateKbps: declaredKbps, sps: Data(sps), pps: Data(data[(spsEnd + 3)..<ppsEnd])
        )
        guard let format else { throw bad }
        nalLengthBytes = lengthBytes
        return format
    }

    /// HEVCDecoderConfigurationRecord（ISO/IEC 14496-15）。大きさは、送り手（自分）の申告を使う。
    private mutating func hevcConfiguration(_ record: [UInt8]) throws -> VideoFormat {
        let bad = UnsupportedMedia(problem: .codec)
        var at = 0
        func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count > 0, at + count <= record.count else { throw bad }
            defer { at += count }
            return record[at..<at + count]
        }
        func number(_ bytes: Int) throws -> Int { try take(bytes).reduce(0) { $0 << 8 | Int($1) } }
        let lengthBytes = Int(try take(22).last! & 3) + 1
        var sets: [Int: Data] = [:]
        for _ in 0..<(try number(1)) {
            let type = try number(1) & 0x3F
            for _ in 0..<(try number(2)) {
                let nal = Data(try take(try number(2)))
                sets[type] = sets[type] ?? nal
            }
        }
        guard lengthBytes != 3, let size = declaredSize, let vps = sets[32], let sps = sets[33], let pps = sets[34], let format = try? VideoFormat(
            width: size.width, height: size.height, fps: declaredFps, bitrateKbps: declaredKbps, sps: sps, pps: pps, codec: .hevc, vps: vps
        ) else { throw bad }
        nalLengthBytes = lengthBytes
        return format
    }

    /// 長さで区切った NAL を、開始符号で区切る形に直す。形（SPS・PPS）と区切りの印は `VideoFormat` で渡すので外す。
    private func annexB(_ data: [UInt8], from: Int) -> Data? {
        var out = Data(capacity: data.count + 16)
        var at = from
        while at + nalLengthBytes <= data.count {
            let length = data[at..<at + nalLengthBytes].reduce(0) { $0 << 8 | Int($1) }
            at += nalLengthBytes
            guard length <= data.count - at else { return nil }
            if length > 0, !Nal.isConfiguration(data[at], codec) {
                out.append(contentsOf: [0, 0, 0, 1])
                out.append(contentsOf: data[at..<at + length])
            }
            at += length
        }
        return out.isEmpty ? nil : out
    }

    /// AudioSpecificConfig（ISO/IEC 14496-3）。AAC-LC と、それを土台にした HE-AAC だけ。
    private static func audioFormat(_ asc: Data) -> AudioFormat? {
        let bytes = [UInt8](asc)
        guard bytes.count >= 2 else { return nil }
        let index = Int(bytes[0] & 7) << 1 | Int(bytes[1] >> 7)
        let channels = Int(bytes[1] >> 3 & 0x0F)
        guard [2, 5, 29].contains(bytes[0] >> 3), sampleRates.indices.contains(index) else { return nil }
        return try? AudioFormat(sampleRate: sampleRates[index], channels: channels, asc: asc)
    }
}
