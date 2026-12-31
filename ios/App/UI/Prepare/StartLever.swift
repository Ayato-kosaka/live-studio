import SwiftUI

/// 右へ引いて配信を始める。触れただけで世界中に映ってしまわないよう、押すだけでは始めず、少し動いて戻り、引くものだと分かるようにする。
/// 読み上げでは引けないので、「配信を始める」というふつうのボタンになる。
struct StartLever: View {
    private static let height: CGFloat = 68
    private static let knob: CGFloat = 156
    private static let inset: CGFloat = 4
    /// ここまで引いて離すと、始まる。
    private static let confirm: CGFloat = 0.7

    let onStart: () -> Void

    @TextScale private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 引いた割合。
    @State private var at: CGFloat = 0
    @State private var starts = 0

    var body: some View {
        GeometryReader { space in
            let room = max(space.size.width - Self.knob - Self.inset * 2, 1)
            ZStack(alignment: .leading) {
                Track(from: Self.inset + Self.knob + 14)
                Text("配信")
                    .font(TextKind.button.font(scale: min(scale, 1.15)))
                    .foregroundStyle(Paint.white)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 18)
                Text("引いて始める")
                    .font(TextKind.button.font(scale: min(scale, 1.1)))
                    .foregroundStyle(Paint.ink)
                    .lineLimit(1)
                    .padding(.leading, 14)
                    .frame(width: Self.knob, alignment: .leading)
                    .frame(maxHeight: .infinity)
                    .background(Paint.yellow, in: Arrow())
                    .padding(.vertical, Self.inset)
                    .offset(x: Self.inset + at * room)
            }
            .contentShape(.rect)
            .onTapGesture(perform: hint)
            .gesture(HorizontalPan(onMove: { at = min(max($0 / room, 0), 1) }, onEnd: { _, _ in
                let pulled = at >= Self.confirm
                // 始められなければ同じ画面に残るので、つまみを初めに戻す。
                withAnimation(Motion.viewSettle) { at = 0 }
                guard pulled else { return }
                starts += 1
                onStart()
            }))
        }
        .frame(height: Self.height)
        .background(Paint.ink, in: .button)
        .overlay { RoundedRectangle.button.strokeBorder(Paint.groove, lineWidth: Space.hairline) }
        .clipShape(.button)
        .sensoryFeedback(.success, trigger: starts)
        .accessibilityElement()
        .accessibilityLabel("配信を始める")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onStart() }
        .accessibilityIdentifier("start")
    }

    private func hint() {
        guard !reduceMotion else { return }
        withAnimation(Motion.panelOut) { at = 0.16 } completion: { withAnimation(Motion.panelIn) { at = 0 } }
    }

    /// 右へ行くほど明るくなる目。
    private struct Track: View {
        let from: CGFloat

        var body: some View {
            Canvas { context, size in
                for (tick, x) in stride(from: from, to: size.width - 74, by: 12).enumerated() {
                    let height: CGFloat = tick.isMultiple(of: 3) ? 26 : 15
                    var line = context
                    line.opacity = 0.35 + 0.6 * x / size.width
                    line.fill(Path(CGRect(x: x, y: (size.height - height) / 2, width: 2, height: height)), with: .style(Paint.white))
                }
            }
        }
    }

    private struct Arrow: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.addLines([
                    CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX - 24, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
                    CGPoint(x: rect.maxX - 24, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
                ])
                path.closeSubpath()
            }
        }
    }
}
