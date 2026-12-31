import LiveApp
import LiveCore
import LiveMediaCore
import SwiftUI

/// はじめての配信で1回だけ、映像を横に引けることを見せる。奥のコメントをのぞかせる動きは `ViewSwipe.peek`。
struct SwipeHint: View {
    let swipe: ViewSwipe
    let frame: LiveFrame
    let onClose: () -> Void

    @TextScale private var scale

    var body: some View {
        ZStack(alignment: frame.sideways ? .bottomTrailing : .bottom) {
            if !frame.sideways, scale < stackedScale, frame.size.height > 700 { hand }
            board
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frame.sideways ? .bottomTrailing : .bottom)
        .task { await swipe.peek() }
        .onAppear { AccessibilityNotification.Announcement("映像を横に引くと、表示が替わります").post() }
    }

    /// 指で横に引く絵と、引く向き。
    private var hand: some View {
        let end = frame.size.width * 0.58
        return ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                let step = (end - 20) / 5
                for index in 0..<5 {
                    let (x, wide, high): (CGFloat, CGFloat, CGFloat) = (20 + CGFloat(index) * step, step - 7, 26)
                    let mark = Path { path in
                        path.addLines([
                            CGPoint(x: x, y: 10), CGPoint(x: x + wide - 8, y: 10), CGPoint(x: x + wide, y: 10 + high / 2), CGPoint(x: x + wide - 8, y: 10 + high),
                            CGPoint(x: x, y: 10 + high), CGPoint(x: x + 8, y: 10 + high / 2),
                        ])
                        path.closeSubpath()
                    }
                    var faint = context
                    faint.opacity = 0.35 + Double(index) * 0.16
                    faint.fill(mark, with: .style(Paint.yellow))
                    faint.stroke(mark, with: .style(Paint.ink), lineWidth: 2)
                }
            }
            ArtImage(.swipe).frame(width: 172, height: 236).offset(x: end - 18, y: 4)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 250)
        .frame(maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var board: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("映像を横に引くと、\n表示が替わります").textStyle(.title).accessibilityAddTraits(.isHeader)
            FlowLayout(spacing: 22) {
                way("右へ", .comments)
                way("左へ", .video)
            }
            PrimaryButton(title: "わかりました", action: onClose)
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, max(frame.safe.bottom, 14))
        .padding(.trailing, frame.sideways ? frame.safe.trailing : 0)
        .frame(maxWidth: frame.sideways ? 380 + frame.safe.trailing : .infinity, alignment: .leading)
        .background(Paint.panel, in: CutShape(corner: frame.sideways ? .topLeading : .topTrailing, cut: 30))
        .contentShape(.rect)
        .onTapGesture {}
        .onYellow()
    }

    private func way(_ text: String, _ view: LiveView) -> some View {
        HStack(spacing: 9) {
            LineIcon(view.icon, size: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text(text).textStyle(.small)
                Text("\(view.label)だけ").textStyle(.button)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// 画面ロック。映像とコメントは見えたまま、触っても何も起きない。引いて解く。
struct LockCover: View {
    let frame: LiveFrame
    let onUnlock: () -> Void

    @State private var pulled: CGFloat = 0
    @GestureState private var pulling = false

    static let height: CGFloat = 70
    private static let knob: CGFloat = 168

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear.contentShape(.rect).onTapGesture {}
            GeometryReader { space in
                let room = max(space.size.width - Self.knob, 1)
                ZStack(alignment: .leading) {
                    Canvas { context, size in
                        for tick in 0...12 {
                            let x = size.width - 60 - CGFloat(tick) * 11
                            let long = tick % 4 == 0
                            let (width, height): (CGFloat, CGFloat) = long ? (3, 28) : (1.8, 17)
                            var line = context
                            line.opacity = long ? 1 : 0.6
                            line.fill(Path(CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)), with: .style(Paint.text))
                        }
                    }
                    LineIcon(.check).frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 16)
                    HStack(spacing: 9) {
                        LineIcon(.lock, size: 22)
                        Text("引いて解く").font(.custom(TextFont.bold, fixedSize: 15.5)).lineLimit(1).fixedSize()
                    }
                    .foregroundStyle(Paint.buttonText)
                    .frame(width: Self.knob, height: Self.height - 8)
                    .background(Paint.button)
                    .contentShape(.rect)
                    .offset(x: pulled * room)
                    .gesture(
                        DragGesture(minimumDistance: 4, coordinateSpace: .global)
                            .updating($pulling) { _, on, _ in on = true }
                            .onChanged { pulled = min(max($0.translation.width / room, 0), 1) }
                            .onEnded { _ in if pulled >= 0.7 { onUnlock() } }
                    )
                }
            }
            .padding(4)
            .frame(maxWidth: 420)
            .frame(height: Self.height)
            .background(Paint.slab)
            .padding(.horizontal, Space.edge)
            .padding(.bottom, frame.keys)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("画面ロック中。解く")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, onUnlock)
            .accessibilityIdentifier("unlock")
        }
        // 途中で離したら、元の場所へ戻す。
        .onChange(of: pulling) { if !pulling { withAnimation(Motion.restore) { pulled = 0 } } }
    }
}

/// 倍率を細かく合わせる。倍々に効くので、目盛りは比で刻む。
struct ZoomPanel: View {
    let camera: CameraCapabilities
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    /// 1倍から2倍までを10に分けた刻み。
    private static let step: Float = 0.1
    /// これより大きい倍率は、画が粗くなるだけなので、目盛りに出さない。
    private static let most: Float = 10

    var body: some View {
        let zoom = model.status.camera.zoom
        // 端を刻みにそろえる。そろえないと、1倍・2倍の線と数字が出ない。
        let low = (log2(camera.minZoom) / Self.step).rounded(.up) * Self.step
        let high = max((log2(min(camera.maxZoom, Self.most)) / Self.step).rounded(.down) * Self.step, low + Self.step)
        BottomPanel(title: "倍率", onClose: onClose) {
            ValueDial(
                label: camera.facing == .front ? "前のカメラ" : "後ろのカメラ",
                value: min(max(log2(zoom), low), high),
                scale: DialScale(range: low...high, step: Self.step, major: 10, mid: 5, origin: 0),
                text: { zoomText(exp2($0)).dropLast() + "×" },
                tickText: { String(zoomText(exp2($0)).dropLast()) },
                resetText: "1倍に戻す",
                onReset: zoomText(zoom) == "1x" ? nil : { model.setZoom(1) },
                onChange: { model.setZoom(exp2($0)) }
            )
        }
    }
}

/// 引っこんだ操作を出すための、いちばん上の受け皿。この1回では、下の物を何も押さない。
struct RevealCover: View {
    let onReveal: () -> Void

    var body: some View {
        Color.clear
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in onReveal() })
            .accessibilityElement()
            .accessibilityLabel("触ると、操作を出します")
            .accessibilityAction(.default, onReveal)
            .accessibilityIdentifier("reveal")
    }
}
