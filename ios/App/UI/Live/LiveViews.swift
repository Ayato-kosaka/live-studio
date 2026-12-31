import LiveApp
import SwiftUI
import UIKit

extension LiveView {
    var label: String {
        switch self {
        case .comments: "コメント"
        case .both: "両方"
        case .video: "映像"
        }
    }

    var icon: AppIcon {
        switch self {
        case .comments: .viewComments
        case .both: .viewBoth
        case .video: .viewVideo
        }
    }

    /// 映像の面の場所。1 なら右へ出きってコメントだけ、-1 ならコメントが左へ出きって映像だけ。
    var place: CGFloat { CGFloat(1 - rawValue) }
}

/// 横に引いて表示を替えるあいだの、面の場所。
@MainActor @Observable
final class ViewSwipe {
    private(set) var place: CGFloat
    /// 「視差効果を減らす」のときに、移動の代わりに使う濃さ。
    private(set) var alpha = 1.0
    /// 指が付いているか。
    private(set) var held = false
    /// 指が離れて、動き終わったか。
    private(set) var settled = true
    private(set) var view: LiveView
    @ObservationIgnored var reduced = false
    @ObservationIgnored private var turn = 0

    init(_ view: LiveView) {
        self.view = view
        place = view.place
    }

    /// 1回で動くのは、となりの表示まで。`travel` は画面の幅に対する割合。
    func drag(_ travel: CGFloat) {
        turn += 1
        held = true
        guard !reduced else { return }
        settled = false
        place = min(max(view.place + travel, max(view.place - 1, -1)), min(view.place + 1, 1))
    }

    /// 指を離した。替える表示を返す。
    func release(_ travel: CGFloat, width: CGFloat, speed: CGFloat) -> LiveView? {
        held = false
        let way: CGFloat = travel > 0 ? 1 : -1
        if let next = view.neighbor(draggedRight: travel > 0), LiveView.turns(moved: travel * way, width: width, speed: speed * way) { return next }
        settle(view)
        return nil
    }

    /// 動かさずに、その表示から始める。
    func start(_ first: LiveView) {
        view = first
        place = first.place
    }

    func settle(_ next: LiveView) {
        view = next
        turn += 1
        let mine = turn
        guard !reduced else {
            (place, settled, alpha) = (next.place, true, 0)
            withAnimation(Motion.reduced) { alpha = 1 }
            return
        }
        settled = false
        withAnimation(Motion.viewSettle) { place = next.place } completion: {
            if mine == self.turn { self.settled = true }
        }
    }

    /// はじめての案内で、奥のコメントを少しだけのぞかせる。
    func peek() async {
        guard !reduced else { return }
        for _ in 0..<3 {
            guard !Task.isCancelled, !held else { return }
            settled = false
            withAnimation(.easeOut(duration: 0.8)) { place = view.place + (view == .comments ? -0.3 : 0.3) }
            guard (try? await Task.sleep(for: .milliseconds(800))) != nil, !held else { return }
            withAnimation(.easeOut(duration: 0.8)) { place = view.place }
            guard (try? await Task.sleep(for: .milliseconds(800))) != nil else { return }
        }
        if !held { settled = true }
    }
}

/// 横に引いて表示を替える指。縦に送る操作・押し続ける操作と、はっきり見分ける。
struct SidePan: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let onMove: (_ travel: CGFloat) -> Void
    let onEnd: (_ travel: CGFloat, _ speed: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { pan.isEnabled = enabled }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let travel = pan.translation(in: pan.view).x
        switch pan.state {
        case .began, .changed: onMove(travel)
        case .ended, .cancelled: onEnd(travel, pan.state == .ended ? pan.velocity(in: pan.view).x : 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private var downAt: TimeInterval = 0

        /// 左右の端は、前の画面へ戻る操作と、握り直した手のひらのために空けておく。
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window = touch.window else { return true }
            let x = touch.location(in: window).x
            guard x >= 24, x <= window.bounds.width - 24 else { return false }
            downAt = touch.timestamp
            return true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            // 押し続けてから動かすのは、ピントと小窓の操作。
            guard ProcessInfo.processInfo.systemUptime - downAt < 0.5 else { return false }
            let moved = pan.translation(in: pan.view)
            let speed = pan.velocity(in: pan.view)
            let (x, y) = moved == .zero ? (abs(speed.x), abs(speed.y)) : (abs(moved.x), abs(moved.y))
            return x > y * 1.7
        }
    }
}

/// 押し続けた場所。
struct HoldAt: UIGestureRecognizerRepresentable {
    let onHold: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let hold = UILongPressGestureRecognizer()
        hold.minimumPressDuration = 0.5
        return hold
    }

    func handleUIGestureRecognizerAction(_ hold: UILongPressGestureRecognizer, context: Context) {
        if hold.state == .began { onHold(context.converter.localLocation) }
    }
}

/// 引いているあいだ、下に出す表示の目盛り。目盛りのほうが動き、黄の指標は中央で止まっている。
struct ViewDial: View {
    let place: CGFloat

    private static let apart: CGFloat = 128

    var body: some View {
        ZStack(alignment: .top) {
            Canvas { context, size in
                let middle = size.width / 2
                for tick in -16...32 {
                    let long = tick % 8 == 0
                    let x = middle + (CGFloat(tick) / 8 - 1 + place) * Self.apart
                    let (width, height): (CGFloat, CGFloat) = long ? (3, 20) : (1.8, 9)
                    context.fill(Path(CGRect(x: x - width / 2, y: 0, width: width, height: height)), with: .style(Paint.text))
                }
                let mark = Path { path in
                    path.addLines([
                        CGPoint(x: middle - 9, y: 0), CGPoint(x: middle + 9, y: 0), CGPoint(x: middle + 9, y: 9), CGPoint(x: middle + 2, y: 17),
                        CGPoint(x: middle + 2, y: 25), CGPoint(x: middle - 2, y: 25), CGPoint(x: middle - 2, y: 17), CGPoint(x: middle - 9, y: 9),
                    ])
                    path.closeSubpath()
                }
                context.fill(mark, with: .style(Paint.yellow))
                context.stroke(mark, with: .style(Paint.ink), lineWidth: 1.75)
            }
            ZStack {
                ForEach(LiveView.allCases, id: \.self) { view in
                    Text(view.label)
                        .textStyle(.button)
                        .foregroundStyle(abs(view.place - place) < 0.5 ? Paint.text : .text2)
                        .offset(x: (place - view.place) * Self.apart)
                }
            }
            .padding(.top, 28)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 62, alignment: .top)
        .background(Paint.slab)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
