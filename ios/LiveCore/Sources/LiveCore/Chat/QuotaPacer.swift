/// 1日の割り当てを配信の終わりまで保たせるために、取得口を開く間隔を決める（仕様6章）。
///
/// 残りを `horizonMs` かけて使う速さにそろえる。使うほど残りが減り、間隔はなめらかに延びる。
/// 残り 10,000・4時間で始めると、約1時間半は休みなし（約10秒ごと）、2時間で約11秒、5時間で約25秒、10時間で上限の60秒になる。
/// 配信の長さは前もって分からないので、ふだんの2時間を休みなしに近い速さで読むことを優先し、長くなった分は間隔で受け止める。
public struct QuotaPacer: Equatable, Sendable {
    public let horizonMs: Int64
    /// これより遅くはしない。遅くしすぎて会話にならないより、使い切って止まったと知らせる方がよい。
    public let maxPeriodMs: Int64
    /// コメントの取得には使わせない分。追放1回（200）と、配信の終了などの操作が最後まで通るように残す。
    public let reserveUnits: Int

    public init() {
        horizonMs = 4 * 3_600_000
        maxPeriodMs = 60_000
        reserveUnits = 220
    }

    public init(horizonMs: Int64 = 4 * 3_600_000, maxPeriodMs: Int64 = 60_000, reserveUnits: Int = 220) throws {
        try require(horizonMs > 0 && maxPeriodMs > 0 && reserveUnits >= 0, "割り当ての配り方が正しくない")
        self.horizonMs = horizonMs
        self.maxPeriodMs = maxPeriodMs
        self.reserveUnits = reserveUnits
    }

    public func canOpen(remaining: Int, units: Int) -> Bool { remaining - reserveUnits >= units }

    /// 前に開いてから次に開くまでに空ける時間。
    public func periodMs(remaining: Int, msToReset: Int64, units: Int) -> Int64 {
        let opens = (remaining - reserveUnits) / units
        if opens <= 0 { return maxPeriodMs }
        return min(min(horizonMs, max(msToReset, 0)) / Int64(opens), maxPeriodMs)
    }
}
