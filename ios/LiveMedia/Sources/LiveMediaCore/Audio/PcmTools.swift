import Foundation
import Synchronization

/// ステレオの音の待ち行列。書く側（曲の復号）は空きを待ち、読む側（音のスレッド）は待たない。
public final class PcmRing: PcmSource {
    private struct Storage {
        var data: [Float]
        var readAt = 0
        var frames = 0
        var closed = false
    }

    private let capacity: Int
    private let condition = NSCondition()
    /// `condition` を取っているあいだだけ触る。
    private nonisolated(unsafe) var storage: Storage

    public init(capacityFrames: Int) {
        capacity = capacityFrames
        storage = Storage(data: [Float](repeating: 0, count: capacityFrames * 2))
    }

    public var bufferedFrames: Int { condition.withLock { storage.frames } }

    /// 先頭から `count` フレームを書く。空きを待つ。閉じられたら false。
    @discardableResult
    public func write(_ source: [Float], count: Int) -> Bool {
        var done = 0
        condition.lock()
        defer { condition.unlock() }
        while done < count {
            while storage.frames == capacity, !storage.closed { condition.wait() }
            if storage.closed { return false }
            done += put(source, from: done, count: count)
        }
        return true
    }

    /// 空きを待ちながら書くが、待つあいだも `giveUp` を見て、true ならやめる。やめた・閉じられたら false。
    public func write(_ source: [Float], count: Int, giveUp: () -> Bool) -> Bool {
        var done = 0
        while done < count {
            if giveUp() { return false }
            let open = condition.withLock {
                if storage.frames == capacity, !storage.closed { _ = condition.wait(until: Date(timeIntervalSinceNow: 0.05)) }
                if !storage.closed, storage.frames < capacity { done += put(source, from: done, count: count) }
                return !storage.closed
            }
            if !open { return false }
        }
        return true
    }

    /// 待たずに書く。入りきらない分は、古い音から捨てる（いま届いている音を優先する）。
    public func push(_ source: [Float], count: Int) {
        condition.lock()
        defer { condition.unlock() }
        guard !storage.closed else { return }
        let from = max(0, count - capacity)
        let over = storage.frames + (count - from) - capacity
        if over > 0 { skip(over) }
        _ = put(source, from: from, count: count)
    }

    private func put(_ source: [Float], from done: Int, count: Int) -> Int {
        let n = min(count - done, capacity - storage.frames)
        for i in 0..<n {
            let at = (storage.readAt + storage.frames + i) % capacity * 2
            storage.data[at] = source[(done + i) * 2]
            storage.data[at + 1] = source[(done + i) * 2 + 1]
        }
        storage.frames += n
        return n
    }

    private func skip(_ n: Int) {
        storage.readAt = (storage.readAt + n) % capacity
        storage.frames -= n
    }

    public func read(into out: inout [Float]) { _ = pull(into: &out) }

    /// 足りない分は無音で埋める。読めたフレーム数を返す。
    public func pull(into out: inout [Float]) -> Int {
        condition.lock()
        defer { condition.unlock() }
        let wanted = out.count / 2
        let n = min(wanted, storage.frames)
        for i in 0..<n {
            let at = (storage.readAt + i) % capacity * 2
            out[i * 2] = storage.data[at]
            out[i * 2 + 1] = storage.data[at + 1]
        }
        for i in n * 2..<out.count { out[i] = 0 }
        skip(n)
        condition.broadcast()
        return n
    }

    public func clear() {
        condition.withLock {
            skip(storage.frames)
            condition.broadcast()
        }
    }

    public func close() {
        condition.withLock {
            storage.closed = true
            condition.broadcast()
        }
    }
}

/// どんな曲も 48kHz のステレオにそろえる。塊の切れ目で音が飛ばないように、前の塊の終わりを覚えておく。
/// 補間は前後4点（Catmull-Rom）。
public struct Resampler: Sendable {
    private let channels: Int
    private let step: Double
    /// `history` の中での、次に出す音の位置（入力のフレーム単位）。前後に1点と2点が要る。
    private var position = 1.0
    private var history: [Float] = [0, 0]

    /// `channels` が3本以上なら、先頭の2本（左右）だけを使う。
    public init?(inputRate: Int, channels: Int) {
        guard inputRate > 0, channels > 0 else { return nil }
        self.channels = channels
        step = Double(inputRate) / Double(AudioSpec.sampleRate)
    }

    /// `input` は `channels` 本を交互に並べたもの。返すのは左右を交互に並べたもの。
    public mutating func process(_ input: [Float], frames: Int) -> [Float] {
        var joined = history
        joined.reserveCapacity(history.count + frames * 2)
        for i in 0..<frames {
            let left = input[i * channels]
            joined.append(left)
            joined.append(channels == 1 ? left : input[i * channels + 1])
        }
        let total = joined.count / 2
        // 位置 + 2 点先までそろっている音だけを出し、残りは次の塊を待つ。
        let count = position + 2 < Double(total) ? Int(((Double(total) - 2 - position) / step).rounded(.up)) : 0
        var out = [Float](repeating: 0, count: count * 2)
        for n in 0..<count {
            let at = position + Double(n) * step
            let i = Int(at)
            let t = Float(at - Double(i))
            for c in 0...1 {
                out[n * 2 + c] = Self.interpolate(
                    joined[(i - 1) * 2 + c], joined[i * 2 + c], joined[(i + 1) * 2 + c], joined[(i + 2) * 2 + c], t
                )
            }
        }
        position += Double(count) * step
        let drop = min(max(Int(position) - 1, 0), total)
        history = Array(joined[(drop * 2)...])
        position -= Double(drop)
        return out
    }

    private static func interpolate(_ a: Float, _ b: Float, _ c: Float, _ d: Float, _ t: Float) -> Float {
        let cubic = 3 * (b - c) + d - a
        let square = 2 * a - 5 * b + 4 * c - d + t * cubic
        return b + 0.5 * t * (c - a + t * square)
    }
}

/// 音の時刻。拾った数を数えて進めつつ、端末の時計にゆっくり合わせる。
///
/// マイクの 48kHz は、端末の時計とわずかにずれている。数だけで進めると24時間で秒の単位まで口と声がずれ、
/// 時計だけで付けると細かく揺れる。大きく空いたとき（マイクを取り上げられた）は、無音で埋めて追い付く。
struct AudioPtsClock {
    /// `silenceBlocks` 個の無音を `ptsNs` から並べ、そのあとに今のブロックを置く。`drop` なら今のブロックは古いので捨てる。
    struct Slot: Equatable {
        var ptsNs: Int64
        var silenceBlocks = 0
        var drop = false
    }

    private static let gapNs: Int64 = 100_000_000
    /// 1ブロックあたり 0.05ミリ秒まで。
    private static let maxSlewNs: Int64 = 50_000
    private var nextNs: Int64?

    mutating func place(_ measuredNs: Int64) -> Slot {
        let expected = nextNs ?? measuredNs
        let diff = measuredNs - expected
        if diff < -Self.gapNs { return Slot(ptsNs: expected, drop: true) }
        if diff > Self.gapNs {
            let silence = Int(diff / AudioSpec.blockNs)
            nextNs = expected + Int64(silence + 1) * AudioSpec.blockNs
            return Slot(ptsNs: expected, silenceBlocks: silence)
        }
        nextNs = expected + AudioSpec.blockNs + min(max(diff / 64, -Self.maxSlewNs), Self.maxSlewNs)
        return Slot(ptsNs: expected)
    }
}
