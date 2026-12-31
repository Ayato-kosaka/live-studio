import SwiftUI

private let skyStops: [(hour: Double, color: Color)] = [
    (0, Color(hex: 0x1B2450)), (4.5, Color(hex: 0x2B3A78)), (5.8, Color(hex: 0x8C7FB0)), (6.8, Color(hex: 0xFFB49A)), (8.5, Color(hex: 0xA9D4F0)),
    (11, Color(hex: 0x58B7F2)), (14.5, Color(hex: 0x4FA9EA)), (16.3, Color(hex: 0x9CC3E0)), (17.2, Color(hex: 0xFFC46B)), (18, Color(hex: 0xFF8F3A)),
    (18.8, Color(hex: 0xC4527A)), (19.6, Color(hex: 0x4A4A93)), (21, Color(hex: 0x2B3A78)), (24, Color(hex: 0x1B2450)),
]

private func wrapped(_ hour: Double) -> Double {
    let rest = hour.truncatingRemainder(dividingBy: 24)
    return rest < 0 ? rest + 24 : rest
}

/// その時刻（0〜24）の空の色。準備の帯・予約・まとめ・記録だけで使い、配信中の画面には入れない。
func skyColor(_ hour: Double) -> Color {
    let hour = wrapped(hour)
    let next = skyStops.firstIndex { hour < $0.hour } ?? skyStops.count - 1
    let (from, to) = (skyStops[next - 1], skyStops[next])
    return from.color.mix(with: to.color, by: (hour - from.hour) / (to.hour - from.hour), in: .perceptual)
}

/// 空の色の上の字。墨と白のうち、読みやすいほう。朝夕の中間の色では 4:1 まで下がるので、19pt 以上の太い字だけを置く。
func onSky(_ hour: Double) -> Paint {
    let sky = luminance(skyColor(hour)) + 0.05
    return sky / (luminance(StudioTokens.ink) + 0.05) >= (luminance(StudioTokens.white) + 0.05) / sky ? .ink : .white
}

private func luminance(_ color: Color) -> Double {
    let rgb = color.resolve(in: EnvironmentValues())
    return 0.2126 * Double(rgb.linearRed) + 0.7152 * Double(rgb.linearGreen) + 0.0722 * Double(rgb.linearBlue)
}

/// その時刻の空の絵。帯の色と同じ時刻を渡し、絵と帯で朝と夜が食い違わないようにする。
func skyArt(_ hour: Double) -> Art {
    switch wrapped(hour) {
    case 5..<10: .skyMorning
    case 10..<16.5: .skyNoon
    case 16.5..<19.2: .skyEvening
    default: .skyNight
    }
}
