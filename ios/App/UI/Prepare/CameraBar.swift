import LiveApp
import LiveCore
import LiveMediaCore
import SwiftUI

/// 左上のカメラの操作。左から、設定・倍率・前後。カメラを切っている・外からの映像なら、倍率を出さない。
/// どれも映像を見ながら押すので、場所はどの画面でも変えない。
struct CameraBar: View {
    static let height: CGFloat = 56

    let onSettings: () -> Void
    let onZoomDial: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            BarButton(icon: .sliders, label: "設定", spoken: "カメラの設定", action: onSettings)
            if !model.status.camera.off, let camera = model.activeCamera, camera.minZoom < camera.maxZoom {
                seam
                ZoomWindow(camera: camera, onDial: onZoomDial)
            }
            seam
            BarButton(icon: .flipCamera, label: "前後", spoken: "カメラの前後を切り替える") { model.flipCamera() }
        }
        .frame(height: CameraBar.height)
        .background(Paint.slab, in: CutShape())
        .clipShape(CutShape())
        .accessibilityElement(children: .contain)
    }

    private var seam: some View { Paint.groove.frame(width: Space.hairline) }
}

private struct BarButton: View {
    let icon: AppIcon
    let label: String
    let spoken: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                LineIcon(icon, size: 22)
                Text(label).textStyle(.key).lineLimit(1)
            }
            .foregroundStyle(Paint.white)
            .frame(width: 54, height: CameraBar.height)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(spoken)
        .accessibilityShowsLargeContentViewer { Text(spoken) }
    }
}

/// 倍率だけの板。
struct ZoomSteps: View {
    let camera: CameraCapabilities

    var body: some View {
        if camera.minZoom < camera.maxZoom { ZoomWindow(camera: camera).background(Paint.slab, in: CutShape(corner: .topLeading)) }
    }
}

/// 倍率の窓。いまの倍率をいつも真ん中に大きく出し、両どなりの倍率へは1回で移れる。横に引けば、そのあいだの倍率になる。
/// 真ん中を押すと、大きな目盛りが開く。
private struct ZoomWindow: View {
    private static let cell: CGFloat = 48

    let camera: CameraCapabilities
    var onDial: (() -> Void)?

    @Environment(AppModel.self) private var model
    /// 引いているあいだの倍率。渡す値は 0.1 ごとにそろえる。
    @State private var held: Float?
    @State private var start: Float = 1

    var body: some View {
        let zoom = model.status.camera.zoom
        let shown = roundedZoom(zoom)
        let steps = zoomSteps(camera)
        HStack(spacing: 0) {
            step(steps.last { $0 < shown - 0.05 })
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(zoomNumber(shown)).font(TextKind.timer.font(scale: 1)).scaleEffect(1.2)
                Text("×").textStyle(.key).padding(.leading, 3)
            }
            .foregroundStyle(Paint.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.top, 10)
            .frame(width: Self.cell, height: CameraBar.height, alignment: .top)
            .contentShape(.rect)
            .onTapGesture { onDial?() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("倍率")
            .accessibilityValue("\(zoomNumber(shown))倍")
            .accessibilityAddTraits(onDial == nil ? .isStaticText : .isButton)
            .accessibilityHint(onDial == nil ? "" : "倍率の目盛りを開く")
            step(steps.first { $0 > shown + 0.05 })
        }
        .background { ZoomTicks(at: held ?? zoom, camera: camera, steps: steps, octave: Self.cell) }
        .clipped()
        .contentShape(.rect)
        .gesture(HorizontalPan(onBegin: { start = zoom }, onMove: { travel in
            let next = min(max(start * exp2(-Float(travel / Self.cell)), camera.minZoom), camera.maxZoom)
            held = next
            if roundedZoom(next) != shown { model.setZoom(roundedZoom(next)) }
        }, onEnd: { _, _ in held = nil }))
        .sensoryFeedback(trigger: steps.last { shown >= $0 - 0.01 }) { _, _ in held == nil ? nil : .selection }
    }

    @ViewBuilder
    private func step(_ zoom: Float?) -> some View {
        if let zoom {
            Text(zoomNumber(zoom))
                .font(TextKind.number.font(scale: 1))
                .foregroundStyle(Paint.text2)
                .padding(.top, 13)
                .frame(width: Self.cell, height: CameraBar.height, alignment: .top)
                .contentShape(.rect)
                .onTapGesture { model.setZoom(zoom) }
                .accessibilityLabel("\(zoomNumber(zoom))倍にする")
                .accessibilityAddTraits(.isButton)
        } else {
            Color.clear.frame(width: Self.cell, height: CameraBar.height)
        }
    }
}

/// 目は 0.1倍ごと。2倍で同じ幅だけ動くようにし、選べる倍率だけを長くする。
private struct ZoomTicks: View {
    let at: Float
    let camera: CameraCapabilities
    let steps: [Float]
    let octave: CGFloat

    var body: some View {
        Canvas { context, size in
            let at = max(at, 0.1)
            let from = Int((max(camera.minZoom, at / 3) * 10 - 0.01).rounded(.up)), to = Int((min(camera.maxZoom, at * 3) * 10 + 0.01).rounded(.down))
            guard from <= to else { return }
            // 倍率が上がるほど目が詰まるので、2倍から先は間引く。
            for tick in from...to where tick <= 20 || tick.isMultiple(of: 5) {
                let zoom = Float(tick) / 10
                let long = steps.contains { abs($0 - zoom) < 0.02 }
                let (width, height): (CGFloat, CGFloat) = long ? (2, 13) : (1.4, 7)
                var line = context
                line.opacity = long ? 1 : 0.6
                let x = size.width / 2 + octave * CGFloat(log2(zoom / at))
                line.fill(Path(CGRect(x: x - width / 2, y: size.height - height, width: width, height: height)), with: .style(Paint.white))
            }
            let mark = Path { path in
                path.addLines([
                    CGPoint(x: size.width / 2 - 8, y: size.height), CGPoint(x: size.width / 2, y: size.height - 9.5), CGPoint(x: size.width / 2 + 8, y: size.height),
                ])
                path.closeSubpath()
            }
            context.stroke(mark, with: .style(Paint.ink), lineWidth: 3)
            context.fill(mark, with: .style(Paint.yellow))
        }
        .accessibilityHidden(true)
    }
}

/// 倍率を大きな目盛りで決める。
struct ZoomPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        BottomPanel(title: "倍率", onClose: onClose) {
            if !model.status.camera.off, let camera = model.activeCamera {
                let zoom = model.status.camera.zoom
                // 目盛りは、2倍で同じ幅だけ動く。
                let low = (log2(camera.minZoom) / 0.05).rounded(.up) * 0.05
                let high = max((log2(camera.maxZoom) / 0.05).rounded(.down) * 0.05, low + 0.05)
                ValueDial(
                    label: camera.facing == .front ? "前のカメラ" : "後ろのカメラ", value: log2(zoom),
                    scale: DialScale(range: low...high, step: 0.05, major: 20, origin: 0),
                    text: { "\(zoomNumber(roundedZoom(exp2($0))))×" }, tickText: { zoomNumber(roundedZoom(exp2($0))) }, resetText: "1倍に戻す",
                    onReset: roundedZoom(zoom) == 1 ? nil : { model.setZoom(1) }
                ) { model.setZoom(min(max(exp2($0), camera.minZoom), camera.maxZoom)) }
            }
        }
    }
}

private func roundedZoom(_ zoom: Float) -> Float { (zoom * 10).rounded() / 10 }

func zoomNumber(_ zoom: Float) -> String { String(zoomText(zoom).dropLast()) }

/// 回線と電池。測れないものは出さない。
struct DevicePills: View {
    let device: DeviceState

    var body: some View {
        SlabTag {
            LineIcon(device.online ? .signal : .signalOff, size: 18)
            if let percent = device.batteryPercent {
                LineIcon(device.charging == true ? .batteryCharging : .battery, size: 18)
                Text("\(percent)%").foregroundStyle(percent < 20 && device.charging != true ? Paint.danger : .white)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(device.spoken)
    }
}

extension DeviceState {
    /// 読み上げる文。
    var spoken: String { [online ? nil : "圏外", batteryPercent.map { "電池 \($0)%" }].compactMap(\.self).joined(separator: "、") }
}
