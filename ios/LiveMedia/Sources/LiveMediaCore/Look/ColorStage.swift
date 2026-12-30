import Foundation
import LiveCore

/// 明るさ・コントラスト・彩度・色温度を、行列1つと中間の持ち上げ1つにまとめる。
/// つまみをいくつ動かしても、GPU の計算は増えない。
public struct ColorAdjust: Equatable, Sendable {
    /// 3行4列。行ごとに R・G・B に掛ける数と、足す数。
    public let rows: [[Float]]
    public let lift: Float

    private static let luma: [Float] = [0.2126, 0.7152, 0.0722]

    /// 何もしないなら nil（計算ごと外す）。顔の補正はここでは見ない。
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

/// 画面全体の色。つまみの分（行列）とフィルター（立体の表）。使わない方は nil。
public struct ColorStage: Sendable {
    public var adjust: ColorAdjust?
    public var filter: ColorFilter?
    public var filterAmount: Float

    /// 何もしないなら nil。知らない ID（新しい版で足したものなど）は、何も掛けない。
    public init?(_ e: EffectSettings) {
        adjust = ColorAdjust(e)
        filterAmount = e.filter?.amount ?? 0
        filter = filterAmount > 0 ? ColorFilters.find(e.filter?.id) : nil
        if adjust == nil, filter == nil { return nil }
    }
}
