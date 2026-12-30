/// 1日の割り当てを配信の終わりまで保たせるために、取得口を開く間隔を決める（仕様6章）。
///
/// 残りを `horizonMs` かけて使う速さにそろえる。使うほど残りが減り、間隔はなめらかに延びる。
/// 残り 10,000・4時間で始めると、約1時間半は休みなし（約10秒ごと）、5時間で約25秒、10時間で約1分半になる。
/// 配信の長さは前もって分からないので、ふだんの2時間を休みなしに近い速さで読むことを優先し、長くなった分は間隔で受け止める。
///
/// 休んでいる間のコメントは、続きの位置から開き直したときにまとめて届く。遅れるだけで失わないので、
/// 途中で使い切って止まるより、間隔を延ばして読み続けるほうを選ぶ。
public struct QuotaPacer: Equatable, Sendable {
    public let horizonMs: Int64
    private static let quietStepMs: Int64 = 5_000
    private static let quietMaxMs: Int64 = 10_000
    private static let statisticsRelaxBelow = 5_000
    private static let statisticsSaveBelow = 1_500

    /// これより遅くはしない。1時間に4回を割ると、読んでいるとは言えない。
    public let maxPeriodMs: Int64
    /// コメントの取得には使わせない分。追放1回（200）と、配信の終了などの操作が最後まで通るように残す。
    public let reserveUnits: Int

    public init() {
        horizonMs = 4 * 3_600_000
        maxPeriodMs = 15 * 60_000
        reserveUnits = 220
    }

    public init(horizonMs: Int64 = 4 * 3_600_000, maxPeriodMs: Int64 = 15 * 60_000, reserveUnits: Int = 220) throws {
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

    /// もう節約が要るとき（`periodMs` が休みを求めているとき）に、コメントの無い接続が `quietOpens` 回続いていたら足す休み。
    /// 誰も話していない時間の分を取っておき、話しはじめたあとに回す。遅れるのは、静けさのあとの最初の1件だけ。
    public func quietExtraMs(quietOpens: Int) -> Int64 {
        min(max(Int64(quietOpens - 1) * Self.quietStepMs, 0), Self.quietMaxMs)
    }

    /// 視聴者数・高評価を読む間隔。1回1単位でも、1分おきに24時間読むとコメント約290回ぶんになるので、残りが減ったら間をあける。
    public func statisticsPeriodMs(remaining: Int) -> Int64 {
        if remaining >= Self.statisticsRelaxBelow { return 60_000 }
        return remaining >= Self.statisticsSaveBelow ? 3 * 60_000 : 10 * 60_000
    }
}
