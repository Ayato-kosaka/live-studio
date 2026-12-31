import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

extension CameraControls {
    /// 手で決めているものがあるか。
    var isManual: Bool { exposureEv != 0 || focus != nil || iso != nil || shutterSec != nil || whiteBalanceK != nil }
}

/// カメラの操作（F-28）。入切はいつも見える所に置き、この端末のカメラでできないものは出さない。
struct CameraPanel: View {
    /// 盤面の中の頁。どれも、閉じると初めの頁へ戻る。
    private enum Page { case main, manual, focus, inset, sound, more }

    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var height
    @TextScale private var scale
    @State private var page = Page.main
    @State private var choosing = false

    private var camera: CameraCapabilities? { model.status.camera.off ? nil : model.activeCamera }
    /// 手で決めてよいカメラ。
    private var adjustable: CameraCapabilities? { model.isOn(.manualCamera) ? camera : nil }

    var body: some View {
        let back = { page = .main }
        Group {
            switch page {
            case .main: main
            case .manual: BottomPanel(title: "明るさを手で決める", onClose: back) { if let adjustable { ManualControls(camera: adjustable, onDone: back) } }
            case .focus: BottomPanel(title: "ピントと色味", onClose: back) { if let adjustable { FocusControls(camera: adjustable) } }
            case .inset: BottomPanel(title: "もう1つのカメラの小窓", onClose: back) { InsetSection() }
            case .sound: SoundPanel(onClose: back)
            case .more: BottomPanel(title: "カメラの細かい設定", onClose: back) { more }
            }
        }
        // 直した結果が見えるように、映像を4割は残す。字が大きいときは、中身を優先する。
        .frame(maxHeight: height == .compact || scale > 1.4 ? .infinity : 540, alignment: .bottom)
        .panel(isPresented: $choosing, dim: true) {
            AssetPicker(kinds: [.image]) { asset in model.change { $0.standbyImageId = asset.id } }
        }
    }

    private var main: some View {
        let controls = model.status.camera
        return BottomPanel(title: "カメラ", onClose: onClose, footer: AnyView(CameraSwitches(camera: camera))) {
            if let adjustable, adjustable.minExposureEv < adjustable.maxExposureEv { exposure(adjustable, controls) }
            VStack(spacing: 0) {
                if camera?.hasStabilization == true {
                    SwitchRow(title: "手ぶれ補正", note: "画角が少し狭くなります", isOn: model.settings.stabilization) { on in model.change { $0.stabilization = on } }
                }
                if let adjustable, adjustable.isoRange != nil || adjustable.shutterRange != nil {
                    SettingRow(title: "ISO とシャッター", icon: .exposure, value: manualText(controls)) { page = .manual }
                }
                if let adjustable, adjustable.hasFocusPoint || adjustable.hasWhiteBalance {
                    SettingRow(title: "ピントと色味", icon: .focus, value: focusText(controls)) { page = .focus }
                }
                if model.isOn(.dualCamera) { SettingRow(title: "もう1つのカメラの小窓", icon: .inset, value: insetText) { page = .inset } }
                SettingRow(title: "使うマイクと音量", icon: .speaker) { page = .sound }
                SettingRow(title: "反転・切り替え・隠すときの絵", icon: .mirror) { page = .more }
            }
            if controls.isManual {
                SecondaryButton(title: "自動に戻す", icon: .undo) { model.adjustCamera { $0 = $0.resettingManual() } }
            }
        }
    }

    @ViewBuilder
    private func exposure(_ camera: CameraCapabilities, _ controls: CameraControls) -> some View {
        // ISO かシャッターを手で決めると、自動の明るさは効かない。
        let fixed = controls.iso != nil || controls.shutterSec != nil
        ValueDial(
            label: "カメラの明るさ", value: controls.exposureEv,
            scale: DialScale(range: (camera.minExposureEv).rounded(.up)...camera.maxExposureEv.rounded(.down), step: 0.1, major: 10, mid: 5, origin: 0),
            text: exposureText, tickText: { exposureText($0).replacing(".0", with: "") }, resetText: "0に戻す",
            onReset: fixed || abs(controls.exposureEv) < 0.05 ? nil : { model.adjustCamera { $0.exposureEv = 0 } }
        ) { value in model.adjustCamera { $0.exposureEv = abs(value) < 0.05 ? 0 : value } }
            .disabled(fixed)
        if fixed { Note(text: "ISO かシャッターを決めているあいだは、自動の明るさは動きません。") }
    }

    @ViewBuilder private var more: some View {
        VStack(spacing: 0) {
            if let layer = model.scenes.active?.camera, layer.facing == .front {
                SwitchRow(title: "左右を反転する", note: layer.mirrored ? "見ている人には、文字が裏返って見えます" : nil, isOn: layer.mirrored) { on in
                    model.changeScenes { $0.changingActive { $0.mirroringCamera(on) } }
                }
            }
            SwitchRow(title: "映像を2回触って、前後を切り替える", isOn: model.settings.doubleTapFlips) { on in model.change { $0.doubleTapFlips = on } }
        }
        let standby = model.settings.standbyImageId.flatMap { id in model.assets.first { $0.id == id } }
        LabeledAction(label: "カメラを切っているあいだの絵", value: standby?.name ?? "「\(AppSettings.standbyText)」") {
            if standby != nil { SecondaryButton(title: "外す") { model.change { $0.standbyImageId = nil } } }
            SecondaryButton(title: "選ぶ") { choosing = true }
        }
        SectionTitle(title: "この画面での映り")
        Choice(options: [false, true], selected: model.settings.fillPreview, label: { $0 ? "画面いっぱい" : "全体" }) { fill in
            model.change { $0.fillPreview = fill }
        }
        Note(text: "手元の見え方だけが変わります。配信に出る絵は、どちらでも同じです。")
    }

    private var insetText: String {
        guard model.capabilities.frontAndBackTogether, let scene = model.scenes.active, let pip = scene.pip, pip.visible else { return "切" }
        return pip.shape(scene.orientation).label
    }

    private func manualText(_ controls: CameraControls) -> String {
        let parts = [controls.shutterSec.map(shutterText), controls.iso.map { "ISO \(Int($0.rounded()))" }].compactMap(\.self)
        return parts.isEmpty ? "自動" : parts.joined(separator: "・")
    }

    private func focusText(_ controls: CameraControls) -> String {
        let parts = [controls.focus == nil ? nil : "固定", controls.whiteBalanceK.map { k in Light.all.first { $0.kelvin == k }?.name ?? "\(k)K" }].compactMap(\.self)
        return parts.isEmpty ? "自動" : parts.joined(separator: "・")
    }
}

/// マイク・カメラ・フラッシュの入切。
private struct CameraSwitches: View {
    let camera: CameraCapabilities?

    @Environment(AppModel.self) private var model

    var body: some View {
        let status = model.status
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                BigSwitch(icon: status.micMuted ? .micOff : .mic, label: "マイク", isOn: !status.micMuted) { _ in model.toggleMute() }
                Paint.groove.frame(width: Space.hairline)
                BigSwitch(icon: status.camera.off ? .cameraOff : .camera, label: "カメラ", isOn: !status.camera.off) { model.setCameraOff(!$0) }
                Paint.groove.frame(width: Space.hairline)
                BigSwitch(icon: .torch, label: "フラッシュ", isOn: status.camera.torch) { model.setTorch($0) }.disabled(camera?.hasTorch != true)
            }
            .fixedSize(horizontal: false, vertical: true)
            if status.camera.off {
                Note(text: "代わりの絵を出しています。声はそのまま入ります。").padding(.horizontal, Space.edge).padding(.vertical, 6)
            } else if camera?.hasTorch != true {
                Note(text: "フラッシュは、後ろのカメラで使えます。").padding(.horizontal, Space.edge).padding(.vertical, 6)
            }
        }
        .overlay(alignment: .top) { Paint.groove.frame(height: Space.hairline) }
    }
}

/// 入切を1回で替える、大きい板。切の物は沈めて見せる。
private struct BigSwitch: View {
    let icon: AppIcon
    let label: String
    let isOn: Bool
    let onChange: (Bool) -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button { onChange(!isOn) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    LineIcon(icon, size: 26)
                    Spacer(minLength: 0)
                    SwitchMark(on: isOn)
                }
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(label).textStyle(.label)
                    Text(isOn ? "入" : "切").textStyle(.heading)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            .foregroundStyle(isEnabled ? Paint.text : .text2)
            .padding(11)
            .frame(maxWidth: .infinity, minHeight: 92)
            .background(isOn ? Paint.panel : .sunk)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityRepresentation { Toggle(label, isOn: Binding(get: { isOn }, set: { onChange($0) })) }
    }
}

/// ISO とシャッターを手で決める。
private struct ManualControls: View {
    let camera: CameraCapabilities
    let onDone: () -> Void

    @Environment(AppModel.self) private var model

    // 写真のカメラと同じ、3分の1段の並び。3つごとに、明るさが2倍・半分になる。
    private static let isos: [Double] = [25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800]
    private static let shutters: [Double] = [4, 5, 6, 8, 10, 13, 15, 20, 25, 30, 40, 50, 60, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000].map { 1 / $0 }

    var body: some View {
        let controls = model.status.camera
        if let range = camera.shutterRange {
            StopDial(label: "シャッター速度", value: controls.shutterSec, stops: Self.shutters.filter { range.contains($0) }, first: 1 / 60, text: shutterText) { value in
                model.adjustCamera { $0.shutterSec = value }
            }
            Note(text: "速くすると、歩いていても景色がぶれにくくなります。夜は 1/60 までにすると、暗くなりません。")
        }
        if let range = camera.isoRange {
            StopDial(
                label: "ISO", value: controls.iso.map(Double.init), stops: Self.isos.filter { range.contains(Float($0)) }, first: 200, text: { "\(Int($0.rounded()))" }
            ) { value in model.adjustCamera { $0.iso = value.map(Float.init) } }
            Note(text: "上げると明るくなり、ざらつきも増えます。")
        }
        HStack(spacing: Space.button) {
            SecondaryButton(title: "両方とも自動に戻す") {
                model.adjustCamera {
                    $0.iso = nil
                    $0.shutterSec = nil
                }
            }
            .disabled(controls.iso == nil && controls.shutterSec == nil)
            PrimaryButton(title: "これでよい", action: onDone)
        }
        .padding(.top, 6)
    }
}

/// 決まった並びから選ぶ目盛り。nil は自動。
private struct StopDial: View {
    let label: String
    let value: Double?
    /// この端末のカメラで使える分。
    let stops: [Double]
    let first: Double
    let text: (Double) -> String
    let onChange: @MainActor (Double?) -> Void

    var body: some View {
        // 1つの値しか使えないカメラでは、決めるものが無い。
        if stops.count > 1 {
            ValueDial(
                label: label, value: Float(near(value ?? first)), scale: DialScale(range: 0...Float(stops.count - 1), step: 1, major: 3, spacing: 26),
                text: { value == nil ? "自動" : text(stop($0)) }, tickText: { text(stop($0)) }, resetText: "自動",
                onReset: value == nil ? nil : { onChange(nil) }
            ) { onChange(stop($0)) }
        }
    }

    private func stop(_ at: Float) -> Double { stops[min(max(Int(at.rounded()), 0), stops.count - 1)] }

    private func near(_ value: Double) -> Int { stops.indices.min { abs(log(stops[$0] / value)) < abs(log(stops[$1] / value)) } ?? 0 }
}

/// いる場所の光。色は光そのものの見本で、画面の色の組とは別の物なので、昼も夜も変えない。
private struct Light {
    let name: String
    let kelvin: Int
    let color: Color

    static let all = [
        Light(name: "電球", kelvin: 3_000, color: Color(hex: 0xFFB15C)), Light(name: "蛍光灯", kelvin: 4_000, color: Color(hex: 0xE6F5DC)),
        Light(name: "日なた", kelvin: 5_500, color: Color(hex: 0xFFFDF6)), Light(name: "くもり", kelvin: 6_500, color: Color(hex: 0xD6E4F7)),
        Light(name: "日かげ", kelvin: 7_500, color: Color(hex: 0xA9C8F5)),
    ]
}

/// 映像の1点に固定するピントと、光に合わせた色。
private struct FocusControls: View {
    let camera: CameraCapabilities

    @Environment(AppModel.self) private var model

    var body: some View {
        let controls = model.status.camera
        if camera.hasFocusPoint {
            Choice(options: [false, true], selected: controls.focus != nil, label: { $0 ? "ここに固定" : "自動で追う" }) { fixed in
                model.adjustCamera { $0.focus = fixed ? $0.focus ?? FocusPoint(x: 0.5, y: 0.5) : nil }
            }
            Note(text: controls.focus == nil ? "この盤面を閉じて映像を押すと、そこにピントを合わせて固定します。" : "黄色い枠の所に合わせて、ピントを固定しています。盤面を閉じて映像の別の所を押すと、合わせ直します。")
        }
        if camera.hasWhiteBalance {
            let white = controls.whiteBalanceK
            ValueDial(
                label: "色味", value: Float(white ?? 5_500), scale: DialScale(range: 3_000...7_500, step: 100, major: 10, mid: 5, spacing: 11),
                text: { white == nil ? "自動" : "\(Int($0.rounded()))K" }, tickText: { "\(Int($0.rounded()))" }, resetText: "自動に戻す",
                onReset: white == nil ? nil : { model.adjustCamera { $0.whiteBalanceK = nil } }
            ) { value in model.adjustCamera { $0.whiteBalanceK = Int(value.rounded()) } }
            HStack(spacing: 0) {
                ForEach(Light.all, id: \.kelvin) { light in
                    Tile(label: light.name, selected: white == light.kelvin, action: { model.adjustCamera { $0.whiteBalanceK = light.kelvin } }) {
                        Rectangle().fill(light.color).strokeBorder(Paint.ink, lineWidth: Space.outline).frame(width: 30, height: 22)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Note(text: "いる場所の光を選ぶと、白い物が白く映ります。")
        }
    }
}
