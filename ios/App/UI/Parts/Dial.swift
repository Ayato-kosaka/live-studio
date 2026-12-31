import SwiftUI
import UIKit

/// 目盛りの刻み。`step` が1目、`major` 目ごとに長い線と数字、`mid` 目ごとに中くらいの線。
struct DialScale: Equatable {
    let range: ClosedRange<Float>
    let step: Float
    var major = 10
    var mid: Int?
    /// 初めの値。ここからいまの値までを、太い線で結ぶ。
    var origin: Float?
    var spacing: CGFloat = 13

    var ticks: Int { max(Int(((range.upperBound - range.lowerBound) / step).rounded()), 1) }

    func value(at tick: Int) -> Float { min(range.lowerBound + Float(tick) * step, range.upperBound) }

    /// 近い目にそろえる。
    func snap(_ value: Float) -> Float { self.value(at: min(max(Int(((value - range.lowerBound) / step).rounded()), 0), ticks)) }
}

/// 値を1つ決める盤面。いまの値は指標の真上に大きく出し、目盛りのほうが動く。
/// `onReset` を渡すと、右に、初めの値へ戻すボタンが出る。
struct ValueDial: View {
    let label: String
    let value: Float
    let scale: DialScale
    let text: (Float) -> String
    /// 目盛りの数字。渡さなければ `text` と同じ。
    var tickText: ((Float) -> String)?
    var resetText = "戻す"
    var onReset: (() -> Void)?
    let onChange: (Float) -> Void
    var onEnd: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(label).textStyle(.label).frame(maxWidth: .infinity, alignment: .leading)
                Words(text(value), .value).lineLimit(1).fixedSize()
                Group {
                    if let onReset {
                        Button(action: onReset) {
                            HStack(spacing: 6) {
                                LineIcon(.undo, size: 20)
                                Words(resetText, .label)
                            }
                            .frame(minHeight: 50)
                            .contentShape(.rect)
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityLabel("\(label)を初めの値に戻す")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(minHeight: 52)
            Dial(label: label, value: value, scale: scale, valueText: text(value), tickText: tickText ?? text, onChange: onChange, onEnd: onEnd)
        }
    }
}

/// 一覧の中で、値を1つ決める。並べて置けるよう、`ValueDial` より低い。
struct LabeledSlider: View {
    let label: String
    let value: Float
    var range: ClosedRange<Float> = 0...1
    /// 1目の大きさ。渡さなければ、幅を100に分ける。
    var step: Float?
    var text: (Float) -> String = { "\(Int(($0 * 100).rounded()))" }
    let onChange: (Float) -> Void
    var onEnd: () -> Void = {}

    private var scale: DialScale {
        let origin: Float? = range.lowerBound < 0 && range.upperBound > 0 ? 0 : nil
        guard let step else { return DialScale(range: range, step: (range.upperBound - range.lowerBound) / 100, major: 10, mid: 5, origin: origin, spacing: 6) }
        return DialScale(range: range, step: step, major: max(Int(((range.upperBound - range.lowerBound) / step).rounded()), 1), origin: origin, spacing: 22)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(label).textStyle(.label)
                Spacer()
                Words(text(value), .row)
            }
            Dial(label: label, value: value, scale: scale, valueText: text(value), onChange: onChange, onEnd: onEnd)
        }
    }
}

/// 横に引いて値を決める目盛り。はじくと滑り、近い目で止まる。`tickText` を渡すと、長い線の下に数字を出す。
struct Dial: View {
    let label: String
    let value: Float
    let scale: DialScale
    let valueText: String
    var tickText: ((Float) -> String)?
    let onChange: (Float) -> Void
    var onEnd: () -> Void = {}

    @Environment(\.isEnabled) private var isEnabled
    /// 指の下では、目と目のあいだも動く。渡す値だけを目にそろえる。
    @State private var held: Float?
    @State private var start: Float = 0

    private func clamped(_ value: Float) -> Float { min(max(value, scale.range.lowerBound), scale.range.upperBound) }

    var body: some View {
        DialFace(at: held ?? clamped(value), scale: scale, tickText: tickText, strength: isEnabled ? 1 : 0.4)
            .frame(height: tickText == nil ? 56 : 74)
            .contentShape(.rect)
            .gesture(HorizontalPan(onBegin: { start = clamped(value) }, onMove: move, onEnd: settle))
            .allowsHitTesting(isEnabled)
            .sensoryFeedback(trigger: scale.snap(value)) { _, _ in held == nil ? nil : .selection }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(valueText)
            .accessibilityAdjustableAction { direction in
                // 1目ずつでは終わらないので、長い線の半分ずつ動かす。
                let jump = scale.step * Float(scale.ticks > 40 ? 5 : 1) * (direction == .increment ? 1 : -1)
                onChange(scale.snap(value + jump))
                onEnd()
            }
    }

    private func move(_ travel: CGFloat) {
        let next = clamped(start - Float(travel / scale.spacing) * scale.step)
        let before = scale.snap(held ?? value)
        held = next
        if scale.snap(next) != before { onChange(scale.snap(next)) }
    }

    /// はじいた速さのぶん進んだ所の、近い目で止める。
    private func settle(_ travel: CGFloat, _ velocity: CGFloat) {
        let glide = abs(velocity) > 300 ? velocity * 0.18 : 0
        let last = scale.snap(clamped(start - Float((travel + glide) / scale.spacing) * scale.step))
        if last != scale.snap(held ?? value) { onChange(last) }
        withAnimation(glide == 0 ? Motion.dialSnap : Motion.retract) { held = last } completion: { held = nil }
        onEnd()
    }
}

/// 目盛りの絵。
private struct DialFace: View, Animatable {
    var at: Float
    let scale: DialScale
    let tickText: ((Float) -> String)?
    let strength: Double

    // 動きの途中の値は、画面のスレッドの外からも入る。
    nonisolated var animatableData: Float {
        get { at }
        set { at = newValue }
    }

    private static let top: CGFloat = 17

    var body: some View {
        Canvas { context, size in
            var context = context
            context.opacity = strength
            draw(&context, size)
        }
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        let center = size.width / 2, top = Self.top
        func x(_ value: Float) -> CGFloat { center + CGFloat((value - at) / scale.step) * scale.spacing }
        func line(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat, _ alpha: Double) {
            var context = context
            context.opacity *= alpha
            context.fill(Path(CGRect(x: x - width / 2, y: top, width: width, height: height)), with: .style(Paint.text))
        }

        // 端より先が無いことを、斜線の壁で見せる。
        let left = x(scale.range.lowerBound) - scale.spacing * 0.7, right = x(scale.range.upperBound) + scale.spacing * 0.7
        if left > 0 { wall(context, from: 0, to: left, edge: left) }
        if right < size.width { wall(context, from: right, to: size.width, edge: right) }

        if let origin = scale.origin.map(x) {
            context.fill(Path(CGRect(x: min(origin, center), y: top, width: abs(origin - center), height: 4)), with: .style(Paint.text))
            if abs(origin - center) > 14 {
                context.fill(polygon([(origin - 5, top - 9), (origin + 5, top - 9), (origin, top - 2)]), with: .style(Paint.text))
            }
        }
        let middle = CGFloat((at - scale.range.lowerBound) / scale.step), half = center / scale.spacing + 1
        for tick in max(Int(middle - half), 0)...max(min(Int(middle + half), scale.ticks), 0) {
            let value = scale.value(at: tick), place = x(value)
            if tick.isMultiple(of: scale.major) {
                line(place, 3, 26, 1)
                if let tickText, abs(place - center) > 16 {
                    let number = Text(tickText(value)).font(TextKind.number.font(scale: 1)).foregroundStyle(Paint.text)
                    context.draw(number, at: CGPoint(x: place, y: top + 30), anchor: .top)
                }
            } else if let mid = scale.mid, tick.isMultiple(of: mid) {
                line(place, 1.8, 18, 0.78)
            } else {
                line(place, 1.8, 11, 0.6)
            }
        }

        // 動かない指標。先の線が、目盛りの線に重なる。
        let foot = top + 6 + (tickText == nil ? 24 : 32)
        let index = polygon([
            (center - 10, top - 15), (center + 10, top - 15), (center + 10, top - 4), (center + 2, top + 6),
            (center + 2, foot), (center - 2, foot), (center - 2, top + 6), (center - 10, top - 4),
        ])
        context.fill(index, with: .style(Paint.yellow))
        context.stroke(index, with: .style(Paint.ink), lineWidth: 1.75)
    }

    private func wall(_ context: GraphicsContext, from: CGFloat, to: CGFloat, edge: CGFloat) {
        let height: CGFloat = 26
        var stripes = context
        stripes.clip(to: Path(CGRect(x: from, y: Self.top, width: to - from, height: height)))
        stripes.opacity *= 0.26
        var lines = Path()
        for x in stride(from: from - height, to: to, by: 7) {
            lines.move(to: CGPoint(x: x, y: Self.top + height))
            lines.addLine(to: CGPoint(x: x + height, y: Self.top))
        }
        stripes.stroke(lines, with: .style(Paint.text), lineWidth: 2)
        context.fill(Path(CGRect(x: edge - 1.25, y: Self.top, width: 2.5, height: height)), with: .style(Paint.text))
    }

    private func polygon(_ points: [(CGFloat, CGFloat)]) -> Path {
        Path { path in
            path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
            path.closeSubpath()
        }
    }
}

/// 横に引く操作。縦に動かし始めた指は、まわりの一覧を送る操作に譲る。
struct HorizontalPan: UIGestureRecognizerRepresentable {
    var onBegin: () -> Void = {}
    let onMove: (_ travel: CGFloat) -> Void
    let onEnd: (_ travel: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let travel = pan.translation(in: pan.view).x
        switch pan.state {
        case .began:
            onBegin()
            onMove(travel)
        case .changed: onMove(travel)
        case .ended, .cancelled: onEnd(travel, pan.state == .ended ? pan.velocity(in: pan.view).x : 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }
}
