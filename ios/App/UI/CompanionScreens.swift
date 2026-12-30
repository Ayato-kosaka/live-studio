import LiveApp
import LiveCore
import SwiftUI

/// リモコンで操作される側（F-19）。相手に伝えるアドレスと合言葉。
struct CompanionScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 16) { if let desk = model.desk { content(desk, desk.state) } }.padding(20)
        }
        .page("リモコン")
    }

    @ViewBuilder
    private func content(_ desk: CompanionDesk, _ state: CompanionDeskState) -> some View {
        SwitchRow(
            title: "別の端末から操作できるようにする",
            note: "同じ Wi-Fi の端末でこのアプリを開き、設定の「リモコンとして使う」からつなぎます", isOn: state.on, onChange: desk.turn
        )
        if state.on {
            if state.address == nil {
                NoticeBar(text: "Wi-Fi につないでください。", icon: "wifi.slash")
            } else if let address = state.address, let code = state.code {
                VStack(alignment: .leading, spacing: 14) {
                    LargeValue(label: "アドレス", value: address)
                    LargeValue(label: "合言葉", value: "\(code.code.prefix(4)) \(code.code.suffix(4))")
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Note(text: "あと \(clockText(ms: max(0, code.expiresAtMs - model.nowMs)))。1台つなぐと使い終わります")
                    }
                }
                .card()
            } else {
                if state.blocked { NoticeBar(text: "間違った合言葉が続いたので、無効にしました。") }
                SecondaryButton(title: state.remotes.isEmpty ? "合言葉を出す" : "もう1台つなぐ", icon: "plus", action: desk.renewCode)
            }
            if state.remotes.isEmpty {
                StateLine(on: false, text: "つないでいる端末はありません")
            } else {
                ForEach(Array(state.remotes.enumerated()), id: \.offset) { StateLine(on: true, text: $0.element) }
                SecondaryButton(title: "全部切る", color: Palette.danger, action: desk.disconnectAll)
            }
        }
    }
}

private struct LargeValue: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.subheadline).foregroundStyle(Palette.textMuted)
            Text(value).font(.title.bold().monospaced()).minimumScaleFactor(0.6).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// この端末を、別の端末のリモコンにする（F-19）。
struct CompanionRemoteScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let remote = model.companionRemote {
                    if let status = remote.state.status {
                        RemoteControls(status: status, send: remote.send).disabled(remote.state.phase != .connected)
                        SecondaryButton(title: "リモコンをやめる", action: remote.disconnect)
                    } else {
                        ConnectForm(state: remote.state, connect: remote.connect)
                    }
                }
            }
            .padding(20)
        }
        // どこまで送っていても見えるように、動かない所に置く。
        .safeAreaInset(edge: .top) {
            if model.companionRemote?.state.phase == .reconnecting {
                NoticeBar(text: "つなぎ直しています。", icon: "wifi.slash").padding(.horizontal, 20).padding(.vertical, 8)
            }
        }
        .page("リモコン")
        .onAppear { model.onRemoteScreen(true, camera: Permissions.cameraAndMicrophone) }
        .onDisappear { model.onRemoteScreen(false, camera: Permissions.cameraAndMicrophone) }
    }
}

private struct ConnectForm: View {
    let state: CompanionRemoteState
    let connect: (_ host: String, _ port: Int, _ code: String) -> Void

    @State private var address = ""
    @State private var code = ""

    var body: some View {
        let target = CompanionInput.address(address)
        let ready = CompanionInput.code(code)
        Note(text: "配信する端末の「ほか」から「リモコン」を開き、出てきたものを入れます。")
        if let problem = state.problem { NoticeBar(text: problem.text) }
        LabeledContent("アドレス") {
            TextField("アドレス", text: $address, prompt: Text(verbatim: "192.168.1.20"))
                .keyboardType(.numbersAndPunctuation)
                .field()
                .onChange(of: address) { address = String(address.prefix(21)) }
        }
        LabeledContent("合言葉") {
            TextField("合言葉", text: $code)
                .textInputAutocapitalization(.characters)
                .field()
                .onChange(of: code) { code = String(code.prefix(12)) }
        }
        .autocorrectionDisabled()
        PrimaryButton(title: state.phase == .connecting ? "つないでいます" : "つなぐ") {
            if let target, let ready { connect(target.host, target.port, ready) }
        }
        .disabled(state.phase != .off || target == nil || ready == nil)
    }
}

/// 様子と操作。押した結果は、相手から戻った様子で見せる。
private struct RemoteControls: View {
    let status: CompanionStatus
    let send: (CompanionCommand) -> Void

    @State private var ending = false
    /// 0 まで下げても、上げ直せるように残す。
    @State private var music = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(!status.live ? "準備中" : status.reconnecting ? "つなぎ直し中" : "配信中")
                    .foregroundStyle(status.live && !status.reconnecting ? Palette.danger : Palette.warning)
                if status.live {
                    Text(clockText(ms: status.elapsedMs)).monospacedDigit()
                        .accessibilityLabel("配信を始めてから \(durationText(ms: status.elapsedMs))")
                }
            }
            .font(.headline)
            Note(text: facts.joined(separator: "・"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        HStack {
            ToolButton(icon: status.micMuted ? "mic.slash.fill" : "mic.fill", label: status.micMuted ? "消音中" : "マイク", alert: status.micMuted, state: status.micMuted ? "切" : "入") {
                send(.micMuted(muted: !status.micMuted))
            }
            ToolButton(icon: "arrow.triangle.2.circlepath.camera", label: status.frontCamera ? "前" : "後ろ", state: "カメラ") { send(.frontCamera(front: !status.frontCamera)) }
            ToolButton(icon: status.torch ? "flashlight.on.fill" : "flashlight.off.fill", label: "ライト", active: status.torch, state: status.torch ? "入" : "切") {
                send(.torch(on: !status.torch))
            }
            .disabled(status.frontCamera)
            ToolButton(icon: "record.circle", label: status.recording ? "録画中" : "録画", alert: status.recording, state: status.recording ? "入" : "切") {
                send(.record(on: !status.recording))
            }
            .disabled(!status.live)
        }
        .frame(maxWidth: .infinity)
        SwitchRow(title: "カメラを隠す", isOn: status.cameraOff) { send(.cameraOff(off: $0)) }
        if status.scenes.count > 1 {
            SectionLabel(title: "場面")
            FlowLayout {
                ForEach(status.scenes, id: \.id) { scene in
                    ChoiceChip(title: scene.name, selected: scene.id == status.activeSceneId) { send(.switchScene(sceneId: scene.id)) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if status.minZoom < min(status.maxZoom, 10) {
            RemoteSlider(label: "ズーム", value: status.zoom, range: status.minZoom...min(status.maxZoom, 10), text: zoomText) { send(.zoom(zoom: $0)) }
        }
        RemoteSlider(label: "カメラの明るさ", value: status.exposureEv, range: -2...2, text: exposureText) { send(.exposure(ev: $0)) }
        if music || status.bgmVolume > 0 {
            RemoteSlider(label: "BGM の音量", value: status.bgmVolume, range: 0...1, text: { "\(Int(($0 * 100).rounded()))" }) { send(.bgmVolume(volume: $0)) }
                .onAppear { music = true }
        }
        if !status.layers.isEmpty {
            SectionLabel(title: "この場面に出すもの")
            ForEach(status.layers, id: \.id) { layer in
                SwitchRow(title: layer.name, isOn: layer.visible) { send(.showLayer(layerId: layer.id, visible: $0)) }
            }
        }
        if status.commentPinned { SecondaryButton(title: "コメントの固定を外す", icon: "pin.slash") { send(.unpinComment) } }
        if status.live {
            PrimaryButton(title: "配信を終える", color: Palette.live) { ending = true }
                .alert("配信を終えますか", isPresented: $ending) {
                    Button("終える", role: .destructive) { send(.endLive) }
                    Button("やめる", role: .cancel) {}
                }
        }
    }

    private var facts: [String] {
        [
            status.viewers.map { "YouTube で見ている人 \(countText($0))人" },
            status.live ? speedText(kbps: status.sentKbps) : nil,
            status.batteryPercent.map { "電池 \($0)%" },
            status.thermalLevel >= .hot ? "本体が熱い" : nil,
        ].compactMap(\.self)
    }
}

/// 動かしているあいだは手元の値を見せ、離したら相手の値に戻す。
private struct RemoteSlider: View {
    let label: String
    let value: Float
    let range: ClosedRange<Float>
    let text: (Float) -> String
    let send: (Float) -> Void

    @State private var dragging: Float?

    var body: some View {
        LabeledSlider(label: label, value: min(max(dragging ?? value, range.lowerBound), range.upperBound), range: range, text: text, onChange: { dragging = $0 }) {
            if let dragging { send(dragging) }
            dragging = nil
        }
    }
}
