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

/// フレームの時刻を、送る時刻（ミリ秒）に直す。接続をまたいで1つを使い続ける。
///
/// 切れているあいだも元の時刻は進むので、つなぎ直した後は自然に続きになる。
/// 符号化器の作り直しで元の時刻が 0 に戻ったときだけ、ずらして続きにつなげる（戻った時刻を送ると、受け手が絵を捨てる）。
struct Timeline {
    /// 映像と音の届く順の前後（長くて数百ミリ秒）を、作り直しと取り違えない幅。
    private static let restartUs: Int64 = 2_000_000
    private static let minGapUs: Int64 = 20_000

    private var offsetUs: Int64 = 0
    private var newestUs: Int64 = -1
    private var newestAtMs: Int64 = 0
    private var lastMs: [EncodedFrame.Kind: Int64] = [:]

    mutating func map(_ kind: EncodedFrame.Kind, ptsUs: Int64, nowMs: Int64) -> Int64 {
        if newestUs >= 0, ptsUs + offsetUs < newestUs - Self.restartUs {
            offsetUs = newestUs + max((nowMs - newestAtMs) * 1_000, Self.minGapUs) - ptsUs
        }
        let us = ptsUs + offsetUs
        if us > newestUs {
            newestUs = us
            newestAtMs = nowMs
        }
        let ms = max(us / 1_000, lastMs[kind] ?? -1)
        lastMs[kind] = ms
        return ms
    }
}
