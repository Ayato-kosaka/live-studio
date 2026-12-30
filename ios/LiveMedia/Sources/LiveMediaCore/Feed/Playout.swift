import Foundation
import Synchronization

/// 届いた絵を、いつ出すかを決める。無線では届く間隔が揺れるので、いちばん早く届いた回を基準に `delayUs` だけ遅らせて出す。
/// 基準は直近の10〜20秒で取り直すので、送り手の時計が少し速い・遅いのにも付いていく。Android と同じ数。
public struct PlayoutClock: Sendable {
    private static let windowUs: Int64 = 10_000_000
    private static let jumpUs: Int64 = 2_000_000
    private static let maxWaitUs: Int64 = 1_000_000

    private let delayUs: Int64
    private var windowStartUs: Int64 = 0
    private var currentMin: Int64?
    private var previousMin: Int64?

    public init(delayUs: Int64) { self.delayUs = delayUs }

    /// 送り手の時刻 `ptsUs` のものが、いま届いた。
    public mutating func onArrival(ptsUs: Int64, nowUs: Int64) {
        let offset = nowUs - ptsUs
        // 送り手がつなぎ直した・時刻を付け直した。前の基準は使えない。
        if let base, abs(offset - base) > Self.jumpUs { reset() }
        guard let current = currentMin, nowUs - windowStartUs <= Self.windowUs else {
            previousMin = currentMin
            currentMin = offset
            windowStartUs = nowUs
            return
        }
        currentMin = min(offset, current)
    }

    /// あとどれだけ待って出すか。0 ならすぐ。
    public func waitUs(ptsUs: Int64, nowUs: Int64) -> Int64 {
        min(max(dueUs(ptsUs: ptsUs, nowUs: nowUs) - nowUs, 0), Self.maxWaitUs)
    }

    /// 出す時刻。届くのが遅れたものは、過ぎた時刻になる。
    public func dueUs(ptsUs: Int64, nowUs: Int64) -> Int64 { base.map { ptsUs + $0 + delayUs } ?? nowUs }

    public mutating func reset() {
        currentMin = nil
        previousMin = nil
    }

    private var base: Int64? { currentMin.map { min($0, previousMin ?? $0) } }
}

/// 届いた音を少し溜めてから出す。48kHz・ステレオ。書く側も読む側も待たない。
///
/// `targetFrames` まで溜まってから出し始め、空になったらまた溜め直す（届くのが揺れるたびに細かく途切れるのを防ぐ）。
/// 相手の時計が速くて `maxFrames` を超えたら、古い方を捨てて `targetFrames` に戻す（遅れが積もらないように）。
public final class JitterBuffer: PcmSource {
    private struct State {
        var data: [Float]
        var readAt = 0
        var frames = 0
        var filling = true
    }

    private let target: Int
    private let capacity: Int
    private let state: Mutex<State>

    public init(targetFrames: Int, maxFrames: Int) {
        target = min(max(1, targetFrames), maxFrames)
        capacity = maxFrames
        state = Mutex(State(data: [Float](repeating: 0, count: maxFrames * 2)))
    }

    public func write(_ source: [Float], count: Int) {
        // 1度に入り切らない量は、新しい方だけを残す。
        let from = max(0, count - capacity)
        let adding = count - from
        state.withLock { state in
            if state.frames + adding > capacity { drop(&state, state.frames - max(0, target - adding)) }
            for i in 0..<adding {
                let at = (state.readAt + state.frames + i) % capacity * 2
                state.data[at] = source[(from + i) * 2]
                state.data[at + 1] = source[(from + i) * 2 + 1]
            }
            state.frames += adding
            if state.frames >= target { state.filling = false }
        }
    }

    public func read(into out: inout [Float]) {
        let wanted = out.count / 2
        state.withLock { state in
            let count = state.filling ? 0 : min(wanted, state.frames)
            for i in 0..<count {
                let at = (state.readAt + i) % capacity * 2
                out[i * 2] = state.data[at]
                out[i * 2 + 1] = state.data[at + 1]
            }
            for i in count * 2..<out.count { out[i] = 0 }
            drop(&state, count)
            if count < wanted { state.filling = true }
        }
    }

    public func clear() {
        state.withLock { state in
            drop(&state, state.frames)
            state.filling = true
        }
    }

    private func drop(_ state: inout State, _ count: Int) {
        state.readAt = (state.readAt + count) % capacity
        state.frames -= count
    }
}
