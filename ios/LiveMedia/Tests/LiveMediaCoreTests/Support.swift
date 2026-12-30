import Foundation
import LiveCore
import Synchronization
@testable import LiveMediaCore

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

    mutating func float(_ range: ClosedRange<Float>) -> Float { Float.random(in: range, using: &self) }
}

func videoFrame(_ ms: Int64, key: Bool = false, size: Int = 100) -> EncodedFrame {
    let data = Data([0, 0, 0, 1, key ? 0x65 : 0x41]) + Data(repeating: 0x55, count: size)
    return try! EncodedFrame(kind: .video, data: data, ptsUs: ms * 1_000, isKeyFrame: key)
}

func audioFrame(_ ms: Int64, size: Int = 20) -> EncodedFrame {
    try! EncodedFrame(kind: .audio, data: Data(repeating: 0x11, count: size), ptsUs: ms * 1_000, isKeyFrame: true)
}

func videoFormat(_ width: Int = 1_920, _ height: Int = 1_080, kbps: Int = 6_000) -> VideoFormat {
    try! VideoFormat(width: width, height: height, fps: 30, bitrateKbps: kbps, sps: Data([0x67, 0x42, 0, 0x1F]), pps: Data([0x68, 1]))
}

func audioFormat() -> AudioFormat { try! AudioFormat(asc: Data([0x11, 0x90])) }

/// 順に貯めるだけの入れ物。
final class Collected<Value: Sendable>: Sendable {
    private let values = Mutex<[Value]>([])

    func append(_ value: Value) { values.withLock { $0.append(value) } }

    var all: [Value] { values.withLock { $0 } }
}

func near(_ a: Float, _ b: Float, _ tolerance: Float = 1e-4) -> Bool { abs(a - b) <= tolerance }
func near(_ a: (x: Float, y: Float), _ x: Float, _ y: Float, _ tolerance: Float = 1e-4) -> Bool { near(a.x, x, tolerance) && near(a.y, y, tolerance) }
