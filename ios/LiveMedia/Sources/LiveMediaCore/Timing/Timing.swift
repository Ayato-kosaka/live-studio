import Foundation

/// 時刻はどれも単調時計のナノ秒（iPhone では `CMClockGetHostTimeClock` の値）。映像と音で同じ時計を使う。

/// カメラのコマを、配信のコマ数まで均等に間引く。
public struct FramePacer: Sendable {
    public var fps: Int {
        didSet { if fps != oldValue { nextNs = nil } }
    }

    private var nextNs: Int64?

    public init(fps: Int) { self.fps = max(1, fps) }

    public var intervalNs: Int64 { 1_000_000_000 / Int64(fps) }

    /// この時刻のコマを使うか。
    public mutating func accept(_ atNs: Int64) -> Bool {
        // 届く時刻は数ミリ秒ゆれる。ぴったりで比べると、30fps のカメラから 30fps を取れずに抜けが出る。
        if let next = nextNs, atNs < next - intervalNs / 4 { return false }
        nextNs = nextNs.flatMap { atNs - $0 > intervalNs ? nil : $0 + intervalNs } ?? atNs + intervalNs
        return true
    }
}

/// 配信の開始を 0 にした時刻を作り、必ず前より大きい値だけを通す（戻ると符号化器も受け手も壊れるため）。
public struct PtsGate: Sendable {
    private let startNs: Int64
    private var lastUs: Int64 = -1

    public init(startNs: Int64) { self.startNs = startNs }

    /// 使えないコマ（開始より前・前のコマ以前）なら nil。
    public mutating func next(_ atNs: Int64) -> Int64? {
        guard atNs >= startNs else { return nil }
        let us = (atNs - startNs) / 1_000
        guard us > lastUs else { return nil }
        lastUs = us
        return us
    }

    /// 捨てられないコマ（もう符号化してある映像）の時刻。使えない時刻なら、前のすぐ後に置く。
    public mutating func place(_ atNs: Int64) -> Int64 {
        lastUs = max((atNs - startNs) / 1_000, lastUs + 1)
        return lastUs
    }
}

/// キーフレームの間隔を時刻で守る。符号化器にコマの数で頼むと、熱でコマ数が落ちたとき間隔が延び、YouTube の上限にかかる。
public struct KeyFrameSchedule: Sendable {
    private let intervalUs: Int64
    private var lastKeyUs: Int64?
    private var requestedAtUs: Int64?

    public init(intervalSec: Int) { intervalUs = Int64(intervalSec) * 1_000_000 }

    public mutating func onEncoded(ptsUs: Int64, isKey: Bool) {
        guard isKey else { return }
        lastKeyUs = ptsUs
        requestedAtUs = nil
    }

    /// いま頼むべきか。頼んだ直後は、届くまで1秒待つ。
    public mutating func shouldRequest(ptsUs: Int64) -> Bool {
        guard let last = lastKeyUs, ptsUs - last >= intervalUs else { return false }
        if let asked = requestedAtUs, ptsUs - asked < 1_000_000 { return false }
        requestedAtUs = ptsUs
        return true
    }
}

/// 更新頻度の上限。0 なら1度も通さない。
public struct RateLimiter: Sendable {
    private var lastNs: Int64?

    public init() {}

    public mutating func tryAcquire(nowNs: Int64, maxPerSec: Int) -> Bool {
        guard maxPerSec > 0 else { return false }
        let interval = 1_000_000_000 / Int64(maxPerSec)
        // 映像のコマに合わせて呼ばれるので、少し早くても通す。待つと次のコマまで延び、上限の半分しか出ない。
        if let last = lastNs, nowNs - last < interval - interval / 4 { return false }
        lastNs = nowNs
        return true
    }
}

/// 直近の値の95パーセンタイル。
public struct RollingPercentile: Sendable {
    private let capacity: Int
    private var values: [Float] = []
    private var at = 0

    public init(capacity: Int = 300) { self.capacity = capacity }

    public mutating func add(_ value: Float) {
        if values.count < capacity { values.append(value) } else { values[at] = value }
        at = (at + 1) % capacity
    }

    public var p95: Float? {
        guard !values.isEmpty else { return nil }
        return values.sorted()[max(0, Int((Double(values.count) * 0.95).rounded(.up)) - 1)]
    }

    public mutating func clear() {
        values.removeAll(keepingCapacity: true)
        at = 0
    }
}

/// 数が進まなくなったことを見つける。
public struct StallDetector: Sendable {
    private let limitMs: Int64
    private var last: Int64?
    private var movedAtMs: Int64 = 0

    public init(limitMs: Int64) { self.limitMs = limitMs }

    /// `count` が `limitMs` のあいだ変わっていなければ true。
    public mutating func isStalled(_ count: Int64, nowMs: Int64) -> Bool {
        if count != last {
            last = count
            movedAtMs = nowMs
        }
        return nowMs - movedAtMs >= limitMs
    }

    /// ここから数え直す。
    public mutating func reset() { last = nil }
}

/// 続けて失敗したときに、間隔を延ばしながらやり直す。
public struct RetryDelay: Sendable {
    private let firstMs: Int64
    private let maxMs: Int64
    private var nextMs: Int64

    public init(firstMs: Int64, maxMs: Int64) {
        self.firstMs = firstMs
        self.maxMs = maxMs
        nextMs = firstMs
    }

    public mutating func next() -> Int64 {
        defer { nextMs = min(nextMs * 2, maxMs) }
        return nextMs
    }

    public mutating func reset() { nextMs = firstMs }
}
