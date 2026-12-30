import LiveApp
import LiveCore
import LiveMediaCore
import SwiftUI

/// 音の全部（F-08・F-29）。音量は、いまの場面で使っているものだけを出す。
struct SoundPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        Panel(title: "音", onClose: onClose) {
            microphones
            if model.isOn(.noiseReduction) {
                SwitchRow(title: "まわりの雑音を減らす", note: "風や車の音を小さくします。声が少し細くなります", isOn: model.settings.noiseReduction) { on in
                    model.change { $0.noiseReduction = on }
                }
            }
            VolumeSlider(label: "マイク", mix: \.mic)
            let layers = model.scenes.active?.layers.filter(\.visible) ?? []
            if layers.contains(where: { if case .alert = $0 { true } else { false } }) { VolumeSlider(label: "投げ銭の通知", mix: \.alert) }
            if layers.contains(where: { if case .playlist = $0 { true } else { false } }) { VolumeSlider(label: "動画と曲の貼り付け", mix: \.playlist) }
            if model.scenes.active?.shows(.externalCamera) == true { VolumeSlider(label: "外部カメラ", mix: \.externalCamera) }
            if model.scenes.active?.shows(.screen) == true { VolumeSlider(label: "端末の画面の音", mix: \.screen) }
            if model.isOn(.bgm) { BgmSection() }
        }
    }

    /// 選んだマイクが抜けているときも、端末のマイクだけになったことが分かるように出す。
    @ViewBuilder
    private var microphones: some View {
        if model.isOn(.externalMic), model.microphones.count > 1 || model.settings.microphoneId != nil {
            let used = model.microphones.first { $0.id == model.settings.microphoneId } ?? model.microphones.first(where: \.isBuiltIn)
            Text("使うマイク").font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            FlowLayout {
                ForEach(model.microphones) { microphone in
                    ChoiceChip(title: microphone.isBuiltIn ? "端末のマイク" : microphone.name, selected: microphone == used) {
                        model.change { $0.microphoneId = microphone.isBuiltIn ? nil : microphone.id }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 混ぜる音量。動かしているあいだも、配信にそのまま効く。
/// 5% ずつにする。元の 100% に戻しやすく、指を動かすたびに設定を書き続けないため。
struct VolumeSlider: View {
    let label: String
    let mix: WritableKeyPath<Mix, Float> & Sendable

    @Environment(AppModel.self) private var model

    var body: some View {
        let value = model.settings.mix[keyPath: mix]
        LabeledSlider(label: label, value: value, range: 0...2, text: percentText) { next in
            let next = (next * 20).rounded() / 20
            if next != value { model.change { [mix] in $0.mix[keyPath: mix] = next } }
        }
    }
}

private func percentText(_ value: Float) -> String { "\(Int((value * 100).rounded()))%" }

/// BGM。上から順に流す。
private struct BgmSection: View {
    @Environment(AppModel.self) private var model
    @State private var choosing = false

    var body: some View {
        let tracks = model.settings.bgm?.assetIds ?? []
        LabeledAction(label: "BGM", value: tracks.isEmpty ? "流していません" : "\(tracks.count)曲を順に流しています") {
            if !tracks.isEmpty { SecondaryButton(title: "止める") { model.change { $0.bgm = nil } } }
            SecondaryButton(title: tracks.isEmpty ? "曲を選ぶ" : "足す") { choosing = true }
        }
        .sheet(isPresented: $choosing) { AssetPicker(kinds: [.audio]) { model.addBgm($0.id) } }
        if let bgm = model.settings.bgm {
            ForEach(Array(tracks.enumerated()), id: \.element) { index, id in track(id, index) }
            LabeledSlider(label: "BGM の音量", value: bgm.volume, text: percentText) { next in
                let next = (next * 20).rounded() / 20
                if next != bgm.volume { model.change { $0.bgm?.volume = next } }
            }
            SwitchRow(title: "くり返す", isOn: bgm.loop) { on in model.change { $0.bgm?.loop = on } }
            SwitchRow(title: "話しているあいだは小さくする", isOn: bgm.duckWhileSpeaking) { on in model.change { $0.bgm?.duckWhileSpeaking = on } }
        }
    }

    private func track(_ id: String, _ index: Int) -> some View {
        let name = model.assets.first { $0.id == id }?.displayName ?? "見つからない素材"
        return HStack(spacing: 4) {
            Image(systemName: "music.note").foregroundStyle(Palette.textMuted).accessibilityHidden(true)
            Text(name).font(.subheadline).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Button { model.change { $0.bgm?.assetIds.swapAt(index, index - 1) } } label: {
                Image(systemName: "chevron.up").frame(width: 44, height: 44).contentShape(.rect)
            }
            .disabled(index == 0)
            .accessibilityLabel("\(name)を先にする")
            Button { model.removeBgm(id) } label: { Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(.rect) }
                .accessibilityLabel("\(name)を外す")
        }
        .buttonStyle(.plain)
    }
}
