import LiveApp
import LiveCore
import LiveMedia
import LiveMediaCore
import SwiftUI

// SwiftUI にも同じ名前がある。
typealias LiveScene = LiveCore.Scene
typealias RemoteMaterial = LiveApp.Material
typealias AppScreen = LiveApp.Screen

/// 合成済みの画を映す面。
struct EnginePreview: UIViewRepresentable {
    let engine: any LiveEngine

    func makeCoordinator() -> Coordinator { Coordinator(engine: engine) }

    func makeUIView(context: Context) -> EnginePreviewView {
        let view = EnginePreviewView()
        engine.attachPreview(view)
        return view
    }

    func updateUIView(_ view: EnginePreviewView, context: Context) {}

    static func dismantleUIView(_ view: EnginePreviewView, coordinator: Coordinator) { coordinator.engine.detachPreview(view) }

    final class Coordinator {
        let engine: any LiveEngine
        init(engine: any LiveEngine) { self.engine = engine }
    }
}

/// 映像と操作の並べ方。準備と配信中で同じ場所に置き、始めたときに画面が動かないようにする。
///
/// 映像は画面の全部を使い、操作はその上に重ねる。「画面いっぱい」なら広げて、はみ出した端は見せない。
/// そうでなければ、配信に出る範囲の全部を切らずに、上（横持ちでは左）に寄せて見せる。
/// `overlay` は、`controls` を除いた、切り欠きに掛からない所に重なる。`controls` は、縦持ちでは下（親指の届くところ）、横持ちでは右に置く。
struct StageLayout<Overlay: View, Controls: View>: View {
    let showsPreview: Bool
    /// 描いているあいだは、映像を触る操作をほかに使わない。
    var drawing: DrawingPen?
    @ViewBuilder let overlay: (_ sideways: Bool) -> Overlay
    @ViewBuilder let controls: (_ sideways: Bool) -> Controls

    @Environment(AppModel.self) private var model
    @State private var controlsSize = CGSize.zero

    var body: some View {
        GeometryReader { space in
            let sideways = space.size.width > space.size.height
            ZStack {
                if showsPreview { video(space.safeAreaInsets, sideways).ignoresSafeArea() }
                let layout = sideways ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    ZStack { if drawing == nil { overlay(sideways) } }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    controls(sideways).background { Paint.slab.ignoresSafeArea(edges: sideways ? [.trailing, .vertical] : [.bottom, .horizontal]) }
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { controlsSize = $0 }
                }
            }
        }
        // 盤面で字を打つあいだも、映像と操作は動かさない。
        .ignoresSafeArea(.keyboard)
        .background(Color.black.ignoresSafeArea())
        .onVideo()
    }

    private func video(_ safe: EdgeInsets, _ sideways: Bool) -> some View {
        GeometryReader { screen in
            // 描いているあいだは、端まで描けるように、道具を除いた所に全体を見せる。
            let drawing = drawing != nil
            let width = screen.size.width - (drawing && sideways ? controlsSize.width + safe.leading + safe.trailing : 0)
            let height = screen.size.height - (drawing && !sideways ? controlsSize.height + safe.top + safe.bottom : 0)
            let ratio: CGFloat = model.settings.orientation == .portrait ? 9 / 16 : 16 / 9
            let fill = model.settings.fillPreview && !drawing
            let shown = fill ? max(width, height * ratio) : min(width, height * ratio)
            EnginePreview(engine: model.services.parts.engine)
                .overlay { StageTouch(pen: self.drawing) }
                .overlay { if !drawing { InsetOver() } }
                .frame(width: max(shown, 1), height: max(shown / ratio, 1))
                .padding(.top, drawing ? safe.top : 0)
                .padding(.leading, drawing ? safe.leading : 0)
                .frame(width: screen.size.width, height: screen.size.height, alignment: fill ? .center : sideways ? .leading : .top)
                .clipped()
        }
    }
}

/// お絵描きの色と太さ。
struct DrawingPen: Equatable {
    var color = "#FFFF6B6B"
    var width: Float = 0.012
}

/// 映像を触る操作。広げると倍率、押すとピント、描くときは線。
private struct StageTouch: View {
    let pen: DrawingPen?

    @Environment(AppModel.self) private var model
    @State private var zoomAtStart: Float?
    @State private var points: [Float] = []

    var body: some View {
        GeometryReader { space in
            let size = space.size
            ZStack {
                Color.clear.contentShape(.rect)
                // 固定しているあいだ、どこに合わせたかを出しておく。
                if pen == nil, let focus = model.status.camera.focus {
                    Color.clear
                        .frame(width: 64, height: 64)
                        .markFrame()
                        .position(x: CGFloat(focus.x) * size.width, y: CGFloat(focus.y) * size.height)
                        .allowsHitTesting(false)
                }
                if let pen {
                    StrokePath(points: points)
                        .stroke(Color(argb: pen.color), style: StrokeStyle(
                            lineWidth: CGFloat(pen.width) * min(size.width, size.height), lineCap: .round, lineJoin: .round
                        ))
                }
            }
            .gesture(pen == nil ? nil : draw(size))
            .simultaneousGesture(pen == nil ? magnify : nil)
            // 2回触る操作を使わない人のピントを、2回目を待って遅らせない。
            .gesture(pen == nil && model.settings.doubleTapFlips ? TapGesture(count: 2).onEnded { model.flipCamera() } : nil)
            .onTapGesture { at in
                guard pen == nil, model.activeCamera?.hasFocusPoint == true, size.width > 0, size.height > 0 else { return }
                let point = FocusPoint(x: Float(at.x / size.width), y: Float(at.y / size.height))
                model.adjustCamera { $0.focus = point }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("配信に映っている絵")
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = zoomAtStart ?? model.status.camera.zoom
                zoomAtStart = start
                model.setZoom(start * Float(value.magnification))
            }
            .onEnded { _ in zoomAtStart = nil }
    }

    private func draw(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let x = Float(value.location.x / size.width), y = Float(value.location.y / size.height)
                // 指がほとんど動いていない点は捨てる。長い線でも、点の数の上限に届かないようにする。
                if points.count >= 2, abs(points[points.count - 2] - x) + abs(points[points.count - 1] - y) < 0.004 { return }
                points += [x, y]
            }
            .onEnded { _ in
                if let pen, !points.isEmpty { model.draw(Stroke(points: points, color: pen.color, width: pen.width)) }
                points = []
            }
    }
}

/// 割合の点の並びを結んだ線。点が1つなら、その場の点。
struct StrokePath: Shape {
    let points: [Float]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for index in stride(from: 0, to: points.count - 1, by: 2) {
            let point = CGPoint(x: rect.minX + CGFloat(points[index]) * rect.width, y: rect.minY + CGFloat(points[index + 1]) * rect.height)
            if index == 0 {
                path.move(to: point)
                path.addLine(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        return path
    }
}
