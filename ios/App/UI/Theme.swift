import SwiftUI

/// 色は Android と同じ。暗い配色だけを使う（配信中の画面の電力と、暗い場所での映り込みを抑えるため）。
enum Palette {
    static let background = Color(hex: 0x0B0E11)
    static let surface = Color(hex: 0x151A1F)
    static let surfaceHigh = Color(hex: 0x212930)
    static let outline = Color(hex: 0x38434C)
    static let text = Color(hex: 0xF1F4F6)
    static let textMuted = Color(hex: 0xAAB5BE)
    static let accent = Color(hex: 0x74DDD6)
    static let onAccent = Color(hex: 0x00302E)
    static let accentDark = Color(hex: 0x1C4A48)
    static let live = Color(hex: 0xE5323E)
    static let warning = Color(hex: 0xFFC757)
    static let onWarning = Color(hex: 0x2E2000)
    static let good = Color(hex: 0x7ED895)
    static let danger = Color(hex: 0xFF8A8F)
    static let scrim = Color(hex: 0x0B0E11).opacity(0.7)
    static let quiet = Color(hex: 0x7C868E)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: 1
        )
    }

    /// `#AARRGGBB`。
    init(argb text: String) {
        let value = UInt32(text.dropFirst(), radix: 16) ?? 0xFFFF_FFFF
        self.init(
            .sRGB, red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255,
            opacity: Double(value >> 24 & 0xFF) / 255
        )
    }
}
