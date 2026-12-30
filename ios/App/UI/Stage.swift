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
/// 映像は、配信に出る範囲の全部を切らずに見せる（「画面いっぱい」を選んだときだけ、はみ出した端を隠す）。縦持ちでは上に寄せ、残りの下の帯に操作を置く（親指の届くところ）。
/// 横持ちでは左に寄せ、右の帯に置く。
struct StageLayout<Overlay: View, Controls: View>: View {
    let showsPreview: Bool
    /// 描いているあいだは、映像を触る操作をほかに使わない。
    var drawing: DrawingPen?
    @ViewBuilder let overlay: (_ sideways: Bool) -> Overlay
    @ViewBuilder let controls: (_ sideways: Bool) -> Controls

    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { space in
            let sideways = space.size.width > space.size.height
            let layout = sideways ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                ZStack(alignment: sideways ? .center : .top) {
                    Color.clear
                    if showsPreview {
                        // 描いているあいだは、端まで描けるように全体を見せる。
                        let fill = model.settings.fillPreview && drawing == nil
                        EnginePreview(engine: model.services.parts.engine)
                            .overlay { StageTouch(pen: drawing) }
                            .overlay { if drawing == nil { InsetOver() } }
                            .aspectRatio(model.settings.orientation == .portrait ? 9 / 16 : 16 / 9, contentMode: fill ? .fill : .fit)
                            .frame(maxWidth: fill ? .infinity : nil, maxHeight: fill ? .infinity : nil)
                            .clipShape(.rect(cornerRadius: 12))
                    }
                    if drawing == nil { overlay(sideways) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                controls(sideways)
            }
        }
        .background(Color.black.ignoresSafeArea())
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
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Palette.warning, lineWidth: 2)
                        .frame(width: 68, height: 68)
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

/// 倍率を1回で選ぶ。細かくは映像を2本の指で広げる。
struct ZoomSteps: View {
    let camera: CameraCapabilities

    @Environment(AppModel.self) private var model

    var body: some View {
        let steps = zoomSteps(camera)
        let zoom = model.status.camera.zoom
        let nearest = steps.last { zoom >= $0 - 0.05 } ?? steps.first
        if !steps.isEmpty {
            VStack(spacing: 0) {
                ForEach(steps.reversed(), id: \.self) { step in
                    let on = step == nearest
                    Button { model.setZoom(step) } label: {
                        Text(zoomText(on ? zoom : step))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(on ? Palette.background : Palette.text)
                            .frame(width: 44, height: 44)
                            .background(on ? Palette.text : .clear, in: .circle)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("倍率 \(zoomText(step))")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(3)
            .background(Palette.scrim, in: .capsule)
        }
    }
}

/// 回線と電池。測れないものは出さない。
struct DevicePills: View {
    let device: DeviceState

    var body: some View {
        Pill {
            Image(systemName: !device.online ? "wifi.slash" : device.network == .cellular ? "cellularbars" : "wifi")
                .foregroundStyle(device.online ? Palette.text : Palette.warning)
            if let percent = device.batteryPercent {
                Image(systemName: device.charging == true ? "battery.100percent.bolt" : "battery.75percent")
                    .foregroundStyle(percent < 20 && device.charging != true ? Palette.warning : Palette.text)
                Text("\(percent)%")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([device.online ? nil : "圏外", device.batteryPercent.map { "電池 \($0)%" }].compactMap(\.self).joined(separator: "、"))
    }
}

struct RoundIcon: View {
    let icon: String
    let label: String
    var badge = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Palette.text)
                .frame(width: 48, height: 48)
                .background(Palette.scrim, in: .circle)
                .overlay(alignment: .topTrailing) {
                    if badge { Circle().fill(Palette.live).frame(width: 9, height: 9).padding(9) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge ? "\(label)（新しいお知らせがあります）" : label)
    }
}
