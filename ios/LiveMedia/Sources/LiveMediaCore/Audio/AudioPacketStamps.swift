import Foundation

/// AAC の符号化器から出てきたまとまりの時刻。
///
/// 符号化器は、頭に無音（`leadingFrames`。およそ44ミリ秒）を足してから出すので、入れた時刻をそのまま付けると、声が口より遅れる。
/// その分だけ前にずらし、配信の時刻より前になるもの（頭の無音だけのまとまり）は捨てる。
public struct AudioPacketStamps: Sendable {
    /// AAC-LC・48kHz・ステレオの AudioSpecificConfig（ISO/IEC 14496-3）。
    public static let lcStereo48k = Data([0x11, 0x90])

    private let leadUs: Int64
    private var waiting: [Int64] = []
    private var firstUs: Int64?

    public init(leadingFrames: Int) { leadUs = Int64(max(0, leadingFrames)) * 1_000_000 / Int64(AudioSpec.sampleRate) }

    /// 1ブロックを入れるたびに、その時刻を覚える。
    public mutating func push(_ ptsUs: Int64) {
        if firstUs == nil { firstUs = ptsUs }
        waiting.append(ptsUs)
    }

    /// 次に出てきたまとまりの時刻。捨てるものなら nil。
    public mutating func next() -> Int64? {
        guard let firstUs, !waiting.isEmpty else { return nil }
        let ptsUs = waiting.removeFirst() - leadUs
        return ptsUs >= firstUs ? ptsUs : nil
    }
}
