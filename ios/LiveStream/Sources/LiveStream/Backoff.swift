import Foundation
import LiveCore

/// つなぎ直すまでの間隔（`ReconnectPolicy`）。時計を読まない。
struct Backoff {
    private let policy: ReconnectPolicy
    /// 0〜1 の乱数。
    private let random: @Sendable () -> Double
    private var step = 0

    init(_ policy: ReconnectPolicy, random: @escaping @Sendable () -> Double) {
        self.policy = policy
        self.random = random
    }

    mutating func next() -> Int64 {
        let full = min(Double(policy.initialDelayMs) * pow(policy.multiplier, Double(step)), Double(policy.maxDelayMs))
        // 頭打ちの後は数えない。24時間つなぎ直し続けても桁があふれないように。
        if full < Double(policy.maxDelayMs) { step += 1 }
        return max(1, Int64(full * (1 - policy.jitter * random())))
    }

    mutating func reset() { step = 0 }
}
