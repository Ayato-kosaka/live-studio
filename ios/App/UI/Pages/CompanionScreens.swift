import LiveApp
import LiveCore
import SwiftUI

/// リモコンで操作される側（F-19）。相手に伝えるアドレスと合言葉。
struct CompanionScreen: View {
    @Environment(AppModel.self) private var model
    @TextScale private var scale

    var body: some View {
        if let desk = model.desk {
            let state = desk.state
            let code = state.on && state.address != nil ? state.code : nil
            ScrollPage(title: "リモコン", yellow: true) {
                head(state, code)
                SwitchRow(title: "別の端末から操作できるようにする", note: "同じ Wi-Fi の端末だけがつなげます", isOn: state.on, onChange: desk.turn)
                if state.on { remotes(desk, state) }
                PageSection("できること")
                ForEach(["マイク・カメラ・場面・倍率・明るさを変える", "音楽の大きさを変える・録画する", "反応を出す・コメントの固定を外す", "配信を終える"], id: \.self) { Fact(icon: .check, title: $0) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if state.on, state.address != nil, code == nil {
                    PrimaryButton(title: state.remotes.isEmpty ? "合言葉を出す" : "もう1台つなぐ", icon: .add, action: desk.renewCode).padding(Space.edge).background(Paint.panel).onPanel()
                }
            }
        }
    }

    private func head(_ state: CompanionDeskState, _ code: CompanionCode?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(code == nil ? "三脚に立てたまま、手元のもう1台で操作します" : "操作する端末でこのアプリを開き、設定の「リモコンとして使う」に入れます").textStyle(.heading).accessibilityAddTraits(.isHeader)
            if let code, let address = state.address {
                CodeCards(code: code.code)
                Words("アドレス \(address)", .row)
                TimelineView(.periodic(from: .now, by: 1)) { _ in Words("あと \(clockText(ms: max(0, code.expiresAtMs - model.nowMs)))。1台つなぐと使い終わります", .row) }
            }
            // 字を大きくしているときは、合言葉までの距離を縮める。
            if scale <= 1.6 { ArtImage(.duo).frame(maxWidth: code == nil ? 420 : 270).frame(maxWidth: .infinity) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.edge)
        .padding(.top, 16)
        .background { Paint.yellow.padding(.horizontal, -400) }
        .onYellow()
    }

    @ViewBuilder
    private func remotes(_ desk: CompanionDesk, _ state: CompanionDeskState) -> some View {
        Group {
            if state.address == nil { NoticeBar(text: "Wi-Fi につないでください。", icon: .signalOff) }
            if state.blocked { NoticeBar(text: "間違った合言葉が続いたので、無効にしました。") }
        }
        .padding(.horizontal, Space.edge)
        .padding(.top, 14)
        PageSection("つないでいる端末")
        Group {
            if state.remotes.isEmpty {
                StateLine(on: false, text: "つないでいる端末はありません")
            } else {
                ForEach(Array(state.remotes.enumerated()), id: \.offset) { StateLine(on: true, text: $0.element) }
                SecondaryButton(title: "全部切る", action: desk.disconnectAll)
            }
        }
        .padding(.horizontal, Space.edge)
        .padding(.top, 14)
    }
}

/// 合言葉。離れた端末に打ち込むので、1文字ずつ札に分ける。
private struct CodeCards: View {
    let code: String

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(code.enumerated()), id: \.offset) { at, letter in
                Text(String(letter)).font(.custom(TextFont.number, fixedSize: 34)).foregroundStyle(Paint.ink)
                    .frame(maxWidth: .infinity).frame(height: 58).background(Paint.white)
                    .padding(.leading, at == code.count / 2 ? 9 : 0)
            }
        }
        .frame(maxWidth: 460)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("合言葉 " + code.map(String.init).joined(separator: " "))
    }
}

/// この端末を、別の端末のリモコンにする（F-19）。
struct CompanionRemoteScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let remote = model.companionRemote, let status = remote.state.status {
                RemotePad(status: status, reconnecting: remote.state.phase == .reconnecting, enabled: remote.state.phase == .connected, send: remote.send, leave: remote.disconnect)
            } else {
                ScrollPage(title: "リモコン", yellow: true) {
                    Head(title: "もう1台の配信を、\nこの端末で操作します", art: .remote, width: 104)
                    if let remote = model.companionRemote {
                        VStack(alignment: .leading, spacing: 12) { ConnectForm(state: remote.state, connect: remote.connect) }.padding(.horizontal, Space.edge).padding(.vertical, 16)
                    }
                }
            }
        }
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
        field("アドレス") {
            TextField("アドレス", text: $address, prompt: hint("192.168.1.20"))
                .keyboardType(.numbersAndPunctuation)
                .field()
                .onChange(of: address) { address = String(address.prefix(21)) }
        }
        field("合言葉") {
            TextField("合言葉", text: $code, prompt: hint("合言葉"))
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

    private func field(_ name: String, @ViewBuilder _ input: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).textStyle(.label).accessibilityHidden(true)
            input()
        }
    }
}

/// 様子と操作。押した結果は、相手から戻った様子で見せる。
struct RemotePad: View {
    let status: CompanionStatus
    let reconnecting: Bool
    let enabled: Bool
    let send: (CompanionCommand) -> Void
    let leave: () -> Void

    @State private var ending = false
    /// 0 まで下げても、上げ直せるように残す。
    @State private var music = false

    var body: some View {
        VStack(spacing: 0) {
            // 様子とつなぎ直しは、どこまで送っていても見えるように、動かない所に置く。
            RemoteBar(status: status, leave: leave)
            if reconnecting { NoticeBar(text: "つなぎ直しています。", icon: .signalOff) }
            ScrollView { controls.disabled(!enabled).frame(maxWidth: pageWidth).frame(maxWidth: .infinity) }.scrollCue()
        }
        .background(Paint.panel.ignoresSafeArea())
        .onPanel()
        .environment(\.rowEdge, Space.edge)
        .navigationTitle("リモコン")
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: status.bgmVolume, initial: true) { if status.bgmVolume > 0 { music = true } }
        .confirm("配信を終えますか", isPresented: $ending, yes: "終える") { send(.endLive) }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            if status.scenes.count > 1 { scenes }
            keys
            let farthest = min(status.maxZoom, 10)
            if status.minZoom < farthest {
                RemoteDial(label: "倍率", value: status.zoom, scale: DialScale(range: status.minZoom...farthest, step: 0.1, mid: 5), text: zoomText) { send(.zoom(zoom: $0)) }
            }
            RemoteDial(label: "カメラの明るさ", value: status.exposureEv, scale: DialScale(range: -2...2, step: 0.1, mid: 5, origin: 0), text: exposureText) { send(.exposure(ev: $0)) }
            if music {
                RemoteDial(label: "音楽の大きさ", value: status.bgmVolume * 100, scale: DialScale(range: 0...100, step: 1, mid: 5), text: { "\(Int($0.rounded()))" }) { send(.bgmVolume(volume: $0 / 100)) }
            }
            SwitchRow(title: "カメラを隠す", note: "待機の絵を出します", isOn: status.cameraOff) { send(.cameraOff(off: $0)) }
            if !status.layers.isEmpty {
                PageSection("この場面に出すもの")
                ForEach(status.layers, id: \.id) { layer in
                    SwitchRow(title: layer.name, isOn: layer.visible) { send(.showLayer(layerId: layer.id, visible: $0)) }
                }
            }
            VStack(spacing: Space.button) {
                if status.live { reactions }
                if status.commentPinned { SecondaryButton(title: "コメントの固定を外す", icon: .pin) { send(.unpinComment) } }
                if status.live { PrimaryButton(title: "配信を終える", color: Paint.red) { ending = true }.frame(maxWidth: 240).padding(.top, 20) }
            }
            .padding(.horizontal, Space.edge)
            .padding(.vertical, 16)
        }
    }

    private var scenes: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(status.scenes, id: \.id) { scene in
                    let on = scene.id == status.activeSceneId
                    Button { send(.switchScene(sceneId: scene.id)) } label: {
                        HStack(spacing: 6) {
                            if on { LineIcon(.check, size: 20).foregroundStyle(Paint.yellow) }
                            Text(scene.name).textStyle(.row).lineLimit(2)
                        }
                        .foregroundStyle(on ? Paint.white : .ink)
                        .padding(.horizontal, 14)
                        .frame(minWidth: 84, maxWidth: 180, minHeight: 60)
                        .background(on ? Paint.ink : .white)
                        .contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, Space.edge)
            .padding(.vertical, 14)
        }
        .scrollIndicators(.hidden)
        .background { Paint.yellow.padding(.horizontal, -400) }
        .onYellow()
    }

    /// 見ないで押すことがあるので、大きい升に並べる。
    private var keys: some View {
        HStack(spacing: 0) {
            RemoteKey(icon: status.micMuted ? .micOff : .mic, label: "マイク", state: status.micMuted ? "切" : "入", active: status.micMuted) { send(.micMuted(muted: !status.micMuted)) }
            RemoteKey(icon: .flipCamera, label: "カメラ", state: status.frontCamera ? "前" : "後ろ") { send(.frontCamera(front: !status.frontCamera)) }
            RemoteKey(icon: .torch, label: "ライト", state: status.torch ? "入" : "切", active: status.torch) { send(.torch(on: !status.torch)) }.disabled(status.frontCamera)
            RemoteKey(icon: .record, label: "録画", state: status.recording ? "入" : "切", active: status.recording) { send(.record(on: !status.recording)) }.disabled(!status.live)
        }
        .fixedSize(horizontal: false, vertical: true)
        .groove()
    }

    private var reactions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("反応").textStyle(.label).foregroundStyle(Paint.text2)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(ReactionKind.allCases, id: \.self) { kind in
                    Button { send(.react(kind: kind)) } label: {
                        VStack(spacing: 4) {
                            ArtImage(kind.art).frame(width: 40, height: 40).accessibilityHidden(true)
                            Text(kind.label).textStyle(.small).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity, minHeight: 72)
                        .background(Paint.sunk)
                        .contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("\(kind.label)を出す")
                }
            }
        }
    }
}

/// 配信している端末のいまの様子。赤は、本当に配信しているあいだだけ。
private struct RemoteBar: View {
    let status: CompanionStatus
    let leave: () -> Void

    var body: some View {
        let on = status.live && !status.reconnecting
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text(!status.live ? "準備中" : status.reconnecting ? "つなぎ直し中" : "配信中").textStyle(.button)
                    if status.live { Text(clockText(ms: status.elapsedMs)).textStyle(.timer).accessibilityLabel("配信を始めてから \(durationText(ms: status.elapsedMs))") }
                }
                if !facts.isEmpty { Words(facts.joined(separator: "・"), .small) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            PageIcon(icon: .close, label: "リモコンをやめる", color: .white, action: leave)
        }
        .foregroundStyle(Paint.white)
        .padding(.leading, Space.edge)
        .frame(minHeight: 58)
        .background { (on ? Paint.red : .ink).ignoresSafeArea() }
        .onVideo()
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

private struct RemoteKey: View {
    let icon: AppIcon
    let label: String
    let state: String
    var active = false
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                LineIcon(icon, size: 28)
                Text(label).textStyle(.key)
                Text(state).textStyle(.button)
            }
            .foregroundStyle(!isEnabled ? Paint.text2 : active ? .buttonText : .text)
            .padding(4)
            .frame(maxWidth: .infinity, minHeight: 88, maxHeight: .infinity)
            .background(active && isEnabled ? Paint.button : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(state)
        .accessibilityAddTraits(.isButton)
    }
}

/// 動かしているあいだは手元の値を見せ、離したら相手の値に戻す。
private struct RemoteDial: View {
    let label: String
    let value: Float
    let scale: DialScale
    let text: (Float) -> String
    let send: (Float) -> Void

    @State private var dragging: Float?

    var body: some View {
        ValueDial(
            label: label, value: min(max(dragging ?? value, scale.range.lowerBound), scale.range.upperBound), scale: scale, text: text, onChange: { dragging = $0 },
            onEnd: {
                if let dragging { send(dragging) }
                dragging = nil
            }
        )
        .padding(.vertical, 6)
        .groove()
    }
}
