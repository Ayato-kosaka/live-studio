import Foundation
import LiveCore

/// 明るさ・コントラスト・彩度・色温度を、行列1つと中間の持ち上げ1つにまとめる。
/// つまみをいくつ動かしても、GPU の計算は増えない。
public struct ColorAdjust: Equatable, Sendable {
    /// 3行4列。行ごとに R・G・B に掛ける数と、足す数。
    public let rows: [[Float]]
    public let lift: Float

    private static let luma: [Float] = [0.2126, 0.7152, 0.0722]

    /// 何もしないなら nil（計算ごと外す）。美肌の強さはここでは見ない。
    public init?(_ e: EffectSettings) {
        if e.brightness == 0, e.contrast == 0, e.saturation == 0, e.warmth == 0 { return nil }
        let gains: [Float] = [1 + 0.12 * e.warmth, 1, 1 - 0.16 * e.warmth]
        let s = e.saturation < 0 ? 1 + e.saturation : 1 + 0.6 * e.saturation
        let k = 1 + 0.4 * e.contrast
        rows = (0..<3).map { row in
            (0..<3).map { col in k * ((1 - s) * Self.luma[col] + (row == col ? s : 0)) * gains[col] } + [0.5 * (1 - k)]
        }
        // 絶対値が 1 を超えると明暗が逆転する。
        lift = 0.8 * e.brightness
    }

    /// シェーダーと同じ計算。試験で突き合わせる。
    public func apply(_ rgb: [Float]) -> [Float] {
        rows.map { row in
            let c = min(max(row[0] * rgb[0] + row[1] * rgb[1] + row[2] * rgb[2] + row[3], 0), 1)
            return c + lift * c * (1 - c)
        }
    }
}

/// 美肌の計算のしかた。強さが 0 のときは作らない（計算ごと外す）。
public struct BeautyPlan: Equatable, Sendable {
    /// 元の絵と混ぜる割合。
    public let mix: Float
    /// 画面の何分の1の解像度でぼかすか。
    public let downscale: Int
    /// 周りを見る点の数。8 か 16。
    public let taps: Int

    /// 最大でも元の肌理を少し残す。1 にするとのっぺりする。
    static let maxMix: Float = 0.85
    static let lightLimit: Float = 0.6

    /// 利用者の強さを、熱の制御が許す範囲に収めた目標。
    public static func targetStrength(_ smoothing: Float, cap: BeautyCap) -> Float {
        switch cap {
        case .off: 0
        case .light: min(smoothing, lightLimit)
        case .full: smoothing
        }
    }

    public init?(strength: Float, cap: BeautyCap) {
        guard strength > 0 else { return nil }
        mix = strength * Self.maxMix
        // 消えていく途中も、軽い方の計算で足りる。
        (downscale, taps) = cap == .full ? (2, 16) : (3, 8)
    }
}

/// 強さをゆっくり変える。熱で美肌を切った瞬間に、視聴者に「顔が変わった」と見せないため。
public struct StrengthFader: Sendable {
    private let fullChangeMs: Int64
    private var value: Float = 0
    private var lastMs: Int64?

    public init(fullChangeMs: Int64 = 1_000) { self.fullChangeMs = fullChangeMs }

    public mutating func next(_ target: Float, nowMs: Int64) -> Float {
        guard let last = lastMs else {
            lastMs = nowMs
            value = target
            return value
        }
        lastMs = nowMs
        let step = Float(max(0, nowMs - last)) / Float(fullChangeMs)
        value = target > value ? min(target, value + step) : max(target, value - step)
        return value
    }
}
