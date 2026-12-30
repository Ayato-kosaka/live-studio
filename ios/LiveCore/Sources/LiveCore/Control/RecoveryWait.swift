/// 1段戻すまでの待ち。ふだんは `baseMs`。戻してから `relapseWindowMs` のうちにまた悪くなったら倍にし（最大 `maxFactor` 倍）、
/// 戻したあと `relapseWindowMs` 悪くならなければ `baseMs` に戻す。`baseMs` より短くなることは無い。
struct RecoveryWait {
    static let maxFactor: Int64 = 8

    let baseMs: Int64
    let relapseWindowMs: Int64
    private var factor: Int64 = 1

    /// 最後に戻した時刻。そのあと悪くなったら nil（続けて悪くなっても、倍にするのは1度だけ）。
    private var recoveredAtMs: Int64?

    init(baseMs: Int64, relapseWindowMs: Int64) {
        self.baseMs = baseMs
        self.relapseWindowMs = relapseWindowMs
    }

    mutating func currentMs(at atMs: Int64) -> Int64 {
        settle(atMs)
        return baseMs * factor
    }

    mutating func onRecovered(at atMs: Int64) {
        settle(atMs)
        recoveredAtMs = atMs
    }

    mutating func onWorse(at atMs: Int64) {
        settle(atMs)
        if recoveredAtMs != nil { factor = min(factor * 2, Self.maxFactor) }
        recoveredAtMs = nil
    }

    private mutating func settle(_ atMs: Int64) {
        guard let recovered = recoveredAtMs, atMs &- recovered >= relapseWindowMs else { return }
        factor = 1
        recoveredAtMs = nil
    }
}
