import LiveApp
import LiveCore
import LiveMediaCore
import SwiftUI

/// 音の全部（F-08・F-29）。音量は、いまの場面で使っているものだけを出す。
struct SoundPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        BottomPanel(title: "音", onClose: onClose) {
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
            VStack(spacing: 0) {
                ForEach(model.microphones) { microphone in
                    MicrophoneRow(microphone: microphone, selected: microphone == used) { model.change { $0.microphoneId = microphone.isBuiltIn ? nil : microphone.id } }
                }
            }
        }
    }
}

/// どのマイクか、形で分かるようにする。名前は機器が名乗るもので、型番のことが多い。
private struct MicrophoneRow: View {
    let microphone: AudioInput
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ArtImage(microphone.isBuiltIn ? .micPhone : .micWireless).frame(width: 58, height: 58)
                Text(microphone.isBuiltIn ? "端末のマイク" : microphone.name).textStyle(.row).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                if selected { Done(text: "使っています") }
            }
            .padding(.leading, 8)
            .padding(.trailing, Space.edge)
            .frame(minHeight: 72)
            .background(selected ? Paint.sunk : .clear)
            .contentShape(.rect)
            .groove()
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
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
        PageSection("音楽", kind: .row, color: .text)
        Group {
            if tracks.isEmpty {
                Note(text: "流していません。端末に入っている曲を、順に流せます。").frame(maxWidth: .infinity, alignment: .leading)
                SecondaryButton(title: "曲を選ぶ", icon: .music) { choosing = true }
            } else {
                playing(tracks)
                if tracks.count > 1 { VStack(spacing: 0) { ForEach(Array(tracks.enumerated()), id: \.element) { index, id in track(id, index) } } }
                SecondaryButton(title: "足す", icon: .add) { choosing = true }
            }
        }
        .panel(isPresented: $choosing, dim: true) { AssetPicker(kinds: [.audio]) { model.addBgm($0.id) } }
        if let bgm = model.settings.bgm {
            LabeledSlider(label: "音楽の大きさ", value: bgm.volume, text: percentText) { next in
                let next = (next * 20).rounded() / 20
                if next != bgm.volume { model.change { $0.bgm?.volume = next } }
            }
            SwitchRow(title: "くり返す", isOn: bgm.loop) { on in model.change { $0.bgm?.loop = on } }
            SwitchRow(title: "話しているあいだは小さくする", note: "声が入ると下がり、黙ると戻ります", isOn: bgm.duckWhileSpeaking) { on in model.change { $0.bgm?.duckWhileSpeaking = on } }
        }
        Note(text: "市販の曲を流すと、YouTube で動画が止められたり、広告の収入が権利者に渡ったりすることがあります。").frame(maxWidth: .infinity, alignment: .leading)
    }

    private func name(_ id: String) -> String { model.assets.first { $0.id == id }?.displayName ?? "見つからない素材" }

    private func playing(_ tracks: [String]) -> some View {
        HStack(spacing: 0) {
            LineIcon(.music, size: 34).foregroundStyle(Paint.yellow).frame(width: 76).frame(minHeight: 76, maxHeight: .infinity).background(Paint.ink)
            VStack(alignment: .leading, spacing: 0) {
                Words(tracks.count > 1 ? "\(tracks.count)曲を順に流しています" : name(tracks[0]), .row).lineLimit(2)
                if tracks.count == 1 { Text("流しています").textStyle(.note) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            SecondaryButton(title: "止める") { model.change { $0.bgm = nil } }.fixedSize().padding(.trailing, 10)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Paint.yellow)
        .onYellow()
    }

    private func track(_ id: String, _ index: Int) -> some View {
        let name = name(id)
        return HStack(spacing: 0) {
            LineIcon(.music).foregroundStyle(Paint.text2)
            Text(name).textStyle(.label).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10)
            PageIcon(icon: .up, label: "\(name)を先にする") { model.change { $0.bgm?.assetIds.swapAt(index, index - 1) } }.disabled(index == 0)
            PageIcon(icon: .close, label: "\(name)を外す") { model.removeBgm(id) }
        }
        .groove()
    }
}
