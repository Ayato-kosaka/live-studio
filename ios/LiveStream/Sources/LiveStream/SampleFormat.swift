import Foundation
import LiveCore

/// 1コマの並べ方の替え方。アプリの中は Annex B（開始符号区切り）、MP4 と VideoToolbox は長さ区切り（4バイト）。
public enum SampleFormat {
    /// `avcC`・`hvcC` の中身（ISO/IEC 14496-15）。
    public static func decoderConfiguration(_ format: VideoFormat) throws -> Data {
        var out = ByteSink()
        switch format.codec {
        case .h264: FlvPayload.avcConfiguration(format, into: &out)
        case .hevc: try FlvPayload.hevcConfiguration(format, into: &out)
        }
        return Data(out.bytes)
    }

    /// Annex B → 長さ区切り。SPS などの形は入れない。絵が1つも無ければ空。
    public static func lengthPrefixed(_ annexB: Data, codec: VideoCodec) -> Data {
        var out = Data(capacity: annexB.count + 16)
        annexB.withUnsafeBytes { data in
            Nal.forEachPicture(data, codec: codec) { range in
                withUnsafeBytes(of: UInt32(range.count).bigEndian) { out.append(contentsOf: $0) }
                out.append(contentsOf: UnsafeRawBufferPointer(rebasing: data[range]))
            }
        }
        return out
    }

    /// 長さ区切り → Annex B。SPS などの形は落とす。長さが中身と合わなければ、そこまでを返さず nil。
    public static func annexB(_ lengthPrefixed: UnsafeRawBufferPointer, lengthBytes: Int, codec: VideoCodec) -> Data? {
        guard (1...4).contains(lengthBytes) else { return nil }
        var out = Data(capacity: lengthPrefixed.count + 16)
        var at = 0
        while at < lengthPrefixed.count {
            guard at + lengthBytes <= lengthPrefixed.count else { return nil }
            var length = 0
            for i in 0..<lengthBytes { length = length << 8 | Int(lengthPrefixed[at + i]) }
            at += lengthBytes
            guard length > 0, at + length <= lengthPrefixed.count else { return nil }
            if !Nal.isConfiguration(lengthPrefixed[at], codec) {
                out.append(contentsOf: [0, 0, 0, 1])
                out.append(contentsOf: UnsafeRawBufferPointer(rebasing: lengthPrefixed[at..<at + length]))
            }
            at += length
        }
        return out.isEmpty ? nil : out
    }
}
