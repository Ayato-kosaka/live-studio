import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

extension CameraControls {
    /// 手で決めているものがあるか。
    var isManual: Bool { exposureEv != 0 || focus != nil || iso != nil || shutterSec != nil || whiteBalanceK != nil }
}

/// カメラの操作（F-28）。この端末のカメラでできないものは出さない。
struct CameraPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var choosing = false

    var body: some View {
        let status = model.status
        BottomPanel(title: "カメラ", onClose: onClose) {
            if status.camera.isManual {
                SecondaryButton(title: "自動に戻す", icon: .undo) { model.adjustCamera { $0 = $0.resettingManual() } }
            }
            if !status.camera.off, model.isOn(.manualCamera), let camera = model.activeCamera { CameraAdjustments(camera: camera, controls: status.camera) }
            if model.activeCamera?.hasTorch == true {
                SwitchRow(title: "ライト", isOn: status.camera.torch) { model.setTorch($0) }
            } else if model.activeCamera?.facing == .front {
                SwitchRow(title: "ライト", note: "背面のカメラで使えます", isOn: false) { _ in }.disabled(true)
            }
            if let layer = model.scenes.active?.camera, layer.facing == .front {
                SwitchRow(title: "左右を反転する", note: layer.mirrored ? "見ている人には、文字が裏返って見えます" : nil, isOn: layer.mirrored) { on in
                    model.changeScenes { $0.changingActive { $0.mirroringCamera(on) } }
                }
            }
            if model.activeCamera?.hasStabilization == true {
                SwitchRow(title: "手ぶれ補正", note: "画角が少し狭くなります", isOn: model.settings.stabilization) { on in model.change { $0.stabilization = on } }
            }
            SwitchRow(title: "カメラを隠す", note: "代わりの絵を出します。声はそのまま入ります", isOn: status.camera.off) { model.setCameraOff($0) }
            let standby = model.settings.standbyImageId.flatMap { id in model.assets.first { $0.id == id } }
            LabeledAction(label: "隠しているあいだの絵", value: standby?.name ?? "「\(AppSettings.standbyText)」") {
                if standby != nil { SecondaryButton(title: "外す") { model.change { $0.standbyImageId = nil } } }
                SecondaryButton(title: "選ぶ") { choosing = true }
            }
            Text("この画面での映り").textStyle(.note).frame(maxWidth: .infinity, alignment: .leading)
            Choice(options: [false, true], selected: model.settings.fillPreview, label: { $0 ? "画面いっぱい" : "全体" }) { fill in
                model.change { $0.fillPreview = fill }
            }
        }
        .panel(isPresented: $choosing, dim: true) {
            AssetPicker(kinds: [.image]) { asset in model.change { $0.standbyImageId = asset.id } }
        }
    }
}

private struct CameraAdjustments: View {
    let camera: CameraCapabilities
    let controls: CameraControls

    @Environment(AppModel.self) private var model

    private static let whiteBalances = [
        WhiteBalance(name: "電球", kelvin: 3_000), WhiteBalance(name: "蛍光灯", kelvin: 4_000), WhiteBalance(name: "晴れ", kelvin: 5_500),
        WhiteBalance(name: "くもり", kelvin: 6_500), WhiteBalance(name: "日かげ", kelvin: 7_500),
    ]

    private struct WhiteBalance {
        let name: String
        let kelvin: Int
    }

    var body: some View {
        if camera.hasFocusPoint {
            Note(text: controls.focus == nil ? "映像を押すと、そこにピントを合わせて固定します。" : "ピントを固定しています。")
        }
        if camera.minExposureEv < camera.maxExposureEv {
            LabeledSlider(
                label: "カメラの明るさ", value: controls.exposureEv, range: camera.minExposureEv...camera.maxExposureEv, text: exposureText
            ) { value in model.adjustCamera { $0.exposureEv = value } }
                // ISO かシャッターを手で決めると、自動の明るさは効かない。
                .disabled(controls.iso != nil || controls.shutterSec != nil)
        }
        if let range = camera.isoRange {
            manual("ISO", controls.iso.map(Double.init), Double(range.lowerBound)...Double(range.upperBound), { "\(Int($0.rounded()))" }) { value in
                model.adjustCamera { $0.iso = value.map(Float.init) }
            }
        }
        if let range = camera.shutterRange {
            manual("シャッター速度", controls.shutterSec, range, shutterText) { value in model.adjustCamera { $0.shutterSec = value } }
        }
        if camera.hasWhiteBalance {
            Text("色合い").textStyle(.note).frame(maxWidth: .infinity, alignment: .leading)
            FlowLayout {
                ChoiceChip(title: "自動", selected: controls.whiteBalanceK == nil) { model.adjustCamera { $0.whiteBalanceK = nil } }
                ForEach(Self.whiteBalances, id: \.kelvin) { white in
                    ChoiceChip(title: white.name, selected: controls.whiteBalanceK == white.kelvin) { model.adjustCamera { $0.whiteBalanceK = white.kelvin } }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 自動か、手で決めるか。目盛りは倍々に効かせる（ISO もシャッターも、2倍で1段明るくなるため）。
    @ViewBuilder
    private func manual(
        _ label: String, _ value: Double?, _ range: ClosedRange<Double>, _ text: @escaping (Double) -> String, _ change: @escaping @MainActor (Double?) -> Void
    ) -> some View {
        let low = log(max(range.lowerBound, .leastNormalMagnitude))
        let high = log(max(range.upperBound, range.lowerBound * 2))
        let at = value.map { Float((log(max($0, range.lowerBound)) - low) / (high - low)) }
        LabeledSlider(label: label, value: at ?? 0.5, text: { at == nil ? "自動" : text(exp(low + (high - low) * Double($0))) }) { place in
            change(min(max(exp(low + (high - low) * Double(place)), range.lowerBound), range.upperBound))
        }
        if value != nil { SecondaryButton(title: "\(label)を自動にする") { change(nil) } }
    }
}
