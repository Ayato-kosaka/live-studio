import Foundation
import LiveCore

/// 中身に意味の無いフレーム。順番・時刻・捨て方だけを見る試験に使う。
func videoFrame(_ ms: Int64, key: Bool = false, size: Int = 100) -> EncodedFrame {
    let data = Data([0, 0, 0, 1, key ? 0x65 : 0x41]) + Data(repeating: 0x55, count: size)
    return try! EncodedFrame(kind: .video, data: data, ptsUs: ms * 1_000, isKeyFrame: key)
}

func audioFrame(_ ms: Int64, size: Int = 20) -> EncodedFrame {
    try! EncodedFrame(kind: .audio, data: Data(repeating: 0x11, count: size), ptsUs: ms * 1_000, isKeyFrame: true)
}

func videoFormat(_ width: Int = 1_920, _ height: Int = 1_080) -> VideoFormat {
    try! VideoFormat(width: width, height: height, fps: 30, bitrateKbps: 6_000, sps: Data([0x67, 0x42, 0, 0x1F]), pps: Data([0x68, 1]))
}

func audioFormat() -> AudioFormat { try! AudioFormat(asc: Data([0x11, 0x90])) }

func bytes(_ values: Int...) -> [UInt8] { values.map { UInt8($0) } }

/// 毎回同じ並びになる乱数。
struct Seeded: RandomNumberGenerator {
    var state: UInt64

    init(_ seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func bytes(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &self) } }
}
