import SwiftUI

/// その日の何時か（0〜24）。空の絵と帯の色は、どちらもこの1つの値から決める。
func hourOf(_ date: Date) -> Double {
    let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
    return Double(parts.hour ?? 12) + Double(parts.minute ?? 0) / 60
}

/// 前後6時間の空の色。真ん中の指標が、いまの時刻。時刻は下に字でも出すので、読み上げない。
struct SkyBand: View {
    /// 指標の頭が、帯の上へはみ出す高さ。
    private static let above: CGFloat = 9
    private static let height: CGFloat = 32
    private static let span = 12.0

    let hour: Double

    var body: some View {
        Canvas { context, size in
            let perHour = size.width / Self.span, first = hour - Self.span / 2, top = Self.above
            func x(_ at: Double) -> CGFloat { CGFloat(at - first) * perHour }
            // 色を紙の短冊のように区切る。にじませると、時刻の目が読めない。
            for strip in stride(from: (first * 2).rounded(.down) / 2, to: first + Self.span, by: 0.5) {
                context.fill(Path(CGRect(x: x(strip), y: top, width: perHour / 2 + 1, height: Self.height)), with: .color(skyColor(strip + 0.25)))
            }
            for at in Int(first.rounded(.up))...Int((first + Self.span).rounded(.down)) {
                let named = at.isMultiple(of: 3), ink = onSky(Double(at)), height: CGFloat = named ? 14 : 6
                context.fill(Path(CGRect(x: x(Double(at)) - 1, y: size.height - height, width: 2, height: height)), with: .style(ink))
                guard named else { continue }
                let label = context.resolve(
                    Text("\((at + 24) % 24)").font(.custom(TextFont.number, fixedSize: 21)).foregroundStyle(ink)
                        + Text("時").font(.custom(TextFont.extraBold, fixedSize: 17)).foregroundStyle(ink)
                )
                let left = x(Double(at)) + 5, width = label.measure(in: size).width
                // 指標の下や端に掛かる字は、読めないので出さない。
                let underMark = left < size.width / 2 + 18 && left + width > size.width / 2 - 18
                if !underMark, left > 0, left + width < size.width { context.draw(label, at: CGPoint(x: left, y: top + Self.height / 2 - 1), anchor: .leading) }
            }
            let middle = size.width / 2
            let mark = Path { path in
                path.addLines([
                    CGPoint(x: middle - 10, y: 1), CGPoint(x: middle + 10, y: 1), CGPoint(x: middle + 10, y: 13), CGPoint(x: middle + 2, y: 23),
                    CGPoint(x: middle + 2, y: size.height), CGPoint(x: middle - 2, y: size.height), CGPoint(x: middle - 2, y: 23), CGPoint(x: middle - 10, y: 13),
                ])
                path.closeSubpath()
            }
            context.fill(mark, with: .style(Paint.yellow))
            context.stroke(mark, with: .style(Paint.ink), lineWidth: 1.75)
        }
        .frame(height: Self.height + Self.above)
        .padding(.top, -Self.above)
        .accessibilityHidden(true)
    }
}
