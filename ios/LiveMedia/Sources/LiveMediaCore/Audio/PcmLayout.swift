import Foundation

/// 端末がくれる音の並び方。画面の音（F-20）は、上の桁から並んだ16ビットで届く端末がある。
public struct PcmLayout: Equatable, Sendable {
    public var sampleRate: Int
    public var channels: Int
    public var bits: Int
    public var isFloat: Bool
    public var isBigEndian: Bool
    /// チャンネルごとに分かれて、続けて並んでいる。
    public var isPlanar: Bool

    public init(sampleRate: Int, channels: Int, bits: Int, isFloat: Bool, isBigEndian: Bool, isPlanar: Bool) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.bits = bits
        self.isFloat = isFloat
        self.isBigEndian = isBigEndian
        self.isPlanar = isPlanar
    }

    /// チャンネル交互の、-1〜1 の値に直す。読めない並びなら nil。端数は捨てる。
    public func samples(_ bytes: Data) -> [Float]? {
        guard sampleRate > 0, channels > 0, isFloat ? bits == 32 : bits == 16 || bits == 32 else { return nil }
        let width = bits / 8
        let frames = bytes.count / width / channels
        var out = [Float](repeating: 0, count: frames * channels)
        bytes.withUnsafeBytes { bytes in
            for frame in 0..<frames {
                for channel in 0..<channels {
                    let at = (isPlanar ? channel * frames + frame : frame * channels + channel) * width
                    out[frame * channels + channel] = value(bytes, at)
                }
            }
        }
        return out
    }

    private func value(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> Float {
        if bits == 16 {
            let raw = bytes.loadUnaligned(fromByteOffset: at, as: UInt16.self)
            return Float(Int16(bitPattern: isBigEndian ? raw.bigEndian : raw.littleEndian)) / 32_768
        }
        let raw = bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self)
        let ordered = isBigEndian ? raw.bigEndian : raw.littleEndian
        return isFloat ? Float(bitPattern: ordered) : Float(Int32(bitPattern: ordered)) / 2_147_483_648
    }
}
