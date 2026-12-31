import LiveApp
import LiveCore
import SwiftUI

/// 配信の移り変わり。棒の色は、その時刻の空の色。いちばん多い所に印と値を出し、触ると、その時刻の値に変わる。
/// `oneInk` なら1色で描く（黄の面の上では、空の色が読めないため）。
struct DayChart: View {
    let label: String
    let bars: [DayBar]
    let startedAtMs: Int64
    let durationMs: Int64
    let unit: String
    var height: CGFloat = 184
    var oneInk = false

    @State private var touched: DayBar?
    @Environment(\.surface) private var surface
    @TextScale private var scale

    private static let head: CGFloat = 46
    private static let foot: CGFloat = 30

    var body: some View {
        if let peak = bars.max(by: { $0.value < $1.value }), let last = bars.last {
            let end = max(durationMs, last.toMs)
            let shown = touched ?? peak
            GeometryReader { space in
                let width = space.size.width
                Canvas { context, size in
                    let area = CGRect(x: 0, y: Self.head, width: size.width, height: size.height - Self.head - Self.foot)
                    drawDay(
                        &context, bars, startedAtMs: startedAtMs, endMs: end, in: area, ink: oneInk ? surface.text : nil, line: surface.text,
                        font: .custom(TextFont.bold, fixedSize: 13 * min(scale, 1.2))
                    )
                    value(&context, size, shown, end)
                }
                .overlay(alignment: .topLeading) {
                    let x = min(max(center(shown) / CGFloat(end) * width, 0), width)
                    SelectedMark().offset(x: x - 6, y: Self.head - 9)
                }
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { at in touched = bars.min { abs(center($0) - at.location.x / max(width, 1) * CGFloat(end)) < abs(center($1) - at.location.x / max(width, 1) * CGFloat(end)) } }
                        .onEnded { _ in touched = nil }
                )
            }
            .frame(height: height)
            .accessibilityElement()
            .accessibilityLabel("\(label)の移り変わり。いちばん多いときは\(timeText(epochMs: startedAtMs + peak.fromMs))ごろの\(countText(peak.value))\(unit)")
        }
    }

    private func center(_ bar: DayBar) -> CGFloat { CGFloat(bar.fromMs + bar.toMs) / 2 }

    /// 印の上に、いつの・いくつかを出す。端では、画面の中に収める。
    private func value(_ context: inout GraphicsContext, _ size: CGSize, _ shown: DayBar, _ end: Int64) {
        let grow = min(scale, 1.2)
        let name = context.resolve(
            Text(touched == nil ? "最大" : timeText(epochMs: startedAtMs + shown.fromMs)).font(.custom(TextFont.medium, fixedSize: 13 * grow)).foregroundStyle(surface.text)
        )
        let number = Text(countText(shown.value)).font(.custom(TextFont.number, fixedSize: 24 * grow)) + Text(unit).font(.custom(TextFont.bold, fixedSize: 17 * grow))
        let value = context.resolve(number.foregroundStyle(surface.text))
        let (small, big) = (name.measure(in: size), value.measure(in: size))
        let width = small.width + 5 + big.width
        let x = center(shown) / CGFloat(end) * size.width
        let left = min(max(x - width / 2, 8), max(size.width - width - 8, 8))
        let base: CGFloat = 32
        context.draw(name, at: CGPoint(x: left, y: base - name.firstBaseline(in: size)), anchor: .topLeading)
        context.draw(value, at: CGPoint(x: left + small.width + 5, y: base - value.firstBaseline(in: size)), anchor: .topLeading)
    }
}

/// 棒に塗る空の色。線が白い（地が暗い）ときは、夜の色が沈まないように明るくする。
private func barSky(_ hour: Double, onDark: Bool) -> Color {
    let dark = onDark && !(5..<19.2).contains(hour)
    return dark ? skyColor(hour).mix(with: StudioTokens.white, by: 0.35) : skyColor(hour)
}

/// 棒と、下の時刻の目盛り。画面と、保存する画像の両方で使う。
func drawDay(
    _ context: inout GraphicsContext, _ bars: [DayBar], startedAtMs: Int64, endMs: Int64, in area: CGRect, ink: Color?, line: Color, font: Font
) {
    let most = max(bars.map(\.value).max() ?? 1, 1)
    func x(_ ms: Int64) -> CGFloat { area.minX + CGFloat(ms) / CGFloat(endMs) * area.width }
    let onDark = line == StudioTokens.white || line == SurfaceColors.night.text
    for bar in bars {
        let width = min(max(x(bar.toMs) - x(bar.fromMs) - 1.2, 0.4), 26)
        let height = max(CGFloat(bar.value) / CGFloat(most) * area.height, 1)
        // いちばん高い所を赤で示す。空の色で塗るときは、色の意味が2つになるので付けない。
        let sky = barSky(hourOf(epochMs: startedAtMs + (bar.fromMs + bar.toMs) / 2), onDark: onDark)
        let color = ink == StudioTokens.ink && bar.value == most ? StudioTokens.red : ink ?? sky
        context.fill(Path(CGRect(x: x(bar.fromMs), y: area.maxY - height, width: width, height: height)), with: .color(color))
    }
    context.fill(Path(CGRect(x: area.minX, y: area.maxY, width: area.width, height: 1.5)), with: .color(line))
    for tick in dayTicks(startedAtMs: startedAtMs, lengthMs: endMs) {
        context.fill(Path(CGRect(x: x(tick.atMs) - 1, y: area.maxY, width: 2, height: 6)), with: .color(line))
        let text = context.resolve(Text(tick.text).font(font).foregroundStyle(line))
        let half = text.measure(in: area.size).width / 2
        // 端で切れる字は出さず、目盛りだけにする。
        if x(tick.atMs) - half >= area.minX, x(tick.atMs) + half <= area.maxX { context.draw(text, at: CGPoint(x: x(tick.atMs), y: area.maxY + 7), anchor: .top) }
    }
}

/// 1日のうちの、いつ配信したか。横は0時から24時で、一覧の行どうしで見比べられる。
struct DayStrip: View {
    let bars: [DayBar]
    let startedAtMs: Int64
    let durationMs: Int64

    @Environment(\.night) private var night

    var body: some View {
        Canvas { context, size in
            let from = CGFloat(hourOf(epochMs: startedAtMs)) / 24 * size.width
            let perMs = size.width / (24 * 3_600_000)
            let floor = size.height - 5
            let most = max(bars.map(\.value).max() ?? 1, 1)
            // 細い棒が重なって濁らないように、1本を2pt 以上にまとめる。
            let slot: CGFloat = 3
            let right = min(size.width, from + max(CGFloat(durationMs) * perMs, slot))
            for x in stride(from: from, to: right, by: slot) {
                let ms = Int64((x - from) / perMs), next = ms + Int64(slot / perMs)
                let value = bars.filter { $0.toMs > ms && $0.fromMs <= next }.map(\.value).max() ?? 0
                let height = bars.isEmpty ? floor * 0.35 : CGFloat(value) / CGFloat(most) * floor
                let bar = CGRect(x: x, y: floor - height, width: min(slot - 1, right - x), height: height)
                context.fill(Path(bar), with: .color(barSky(hourOf(epochMs: startedAtMs + ms), onDark: night)))
            }
            context.fill(Path(CGRect(x: 0, y: floor, width: size.width, height: 1)), with: .style(Paint.text))
            for hour in [6, 12, 18] { context.fill(Path(CGRect(x: CGFloat(hour) / 24 * size.width, y: floor, width: 1.5, height: 4)), with: .style(Paint.text)) }
        }
        .accessibilityHidden(true)
    }
}
