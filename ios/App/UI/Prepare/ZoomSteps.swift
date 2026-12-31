import LiveApp
import LiveCore
import LiveMediaCore
import SwiftUI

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
                            .textStyle(.label)
                            .foregroundStyle(on ? Paint.buttonText : .text)
                            .frame(width: Space.touch, height: Space.touch)
                            .background(on ? Paint.button : .clear)
                            .overlay(alignment: .top) { if on { SelectedMark() } }
                            .contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("倍率 \(zoomText(step))")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .background(Paint.slab, in: CutShape(corner: .topLeading))
        }
    }
}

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
        .accessibilityLabel([device.online ? nil : "圏外", device.batteryPercent.map { "電池 \($0)%" }].compactMap(\.self).joined(separator: "、"))
    }
}
