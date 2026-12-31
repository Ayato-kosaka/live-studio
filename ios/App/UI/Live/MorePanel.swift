import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 配信中の画面だけにある操作。準備の画面では渡さない。
struct MoreDesk {
    /// nil なら、書き込めない配信（配信キーだけ・URL から読んでいるだけ）。
    let onWrite: (() -> Void)?
    let onDim: () -> Void
    let onLock: () -> Void
}

/// たまに使う操作。配信中は、いちばん替える場面を頭に置く。
struct MorePanel: View {
    @Binding var panel: PanelKind?
    let startDrawing: (() -> Void)?
    var desk: MoreDesk?

    @Environment(AppModel.self) private var model
    @TextScale private var scale

    private func close() { panel = nil }

    private func open(_ screen: AppScreen) {
        close()
        model.open(screen)
    }

    /// 盤面を閉じてから、`work` をする。
    private func leave(_ work: @escaping () -> Void) -> () -> Void {
        {
            close()
            work()
        }
    }

    var body: some View {
        let status = model.status
        BottomPanel(title: "ほか", onClose: close) {
            if desk != nil { SceneStrip { panel = .scenes } }
            let entries = entries
            // 字を大きくしているときは、1列にして折り返しを減らす。
            let columns = scale >= stackedScale ? 1 : 2
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(stride(from: 0, to: entries.count, by: columns)), id: \.self) { start in
                    GridRow {
                        ForEach(start..<start + columns, id: \.self) { index in
                            if index < entries.count { EntryCell(entry: entries[index], divided: index > start) } else { Color.clear.frame(height: 1) }
                        }
                    }
                    .overlay(alignment: .top) { if start == 0 { Paint.groove.frame(height: Space.hairline) } }
                    .groove()
                }
            }
            .padding(.horizontal, -Space.edge)
            CaptionsRow()
            if status.stage == .live, status.broadcast == nil, model.canReadPublicChat {
                SecondaryButton(title: status.publicLive == nil ? "配信の URL からコメントを読む" : "読んでいる配信", icon: .comment) { panel = .publicChat }
            }
            if desk != nil { SecondaryButton(title: "すべての設定", icon: .gear) { open(.settings) } }
        }
    }

    private var entries: [Entry] {
        let status = model.status
        let live = status.stage == .live
        var all: [Entry] = []
        if let desk {
            if let write = desk.onWrite { all.append(Entry(icon: .comment, label: "コメントを書く", action: leave(write))) }
            all.append(Entry(icon: .dim, label: "画面を暗くする", note: "配信は続きます", action: leave(desk.onDim)))
            all.append(Entry(icon: .lock, label: "画面ロック", note: "触っても動かない", action: leave(desk.onLock)))
        }
        if live, model.isOn(.motion) { all.append(Entry(icon: .clap, label: "反応を出す", note: "拍手・笑い") { panel = .reactions }) }
        all.append(Entry(icon: .speaker, label: "音", note: model.settings.bgm == nil ? "マイクと音楽" : "音楽を流しています") { panel = .sound })
        // 配信中は、左上の「設定」がカメラを開く。
        if desk == nil { all.append(Entry(icon: .camera, label: "カメラ", on: status.camera.isManual) { panel = .camera }) }
        let off = status.camera.off
        all.append(Entry(icon: .cameraOff, label: "カメラを隠す", note: off ? "隠しています" : "待機の絵を出す", on: off, state: off ? "カメラを隠しています" : "カメラを映しています") { model.setCameraOff(!off) })
        if let startDrawing, model.isOn(.drawing) {
            let drawn = model.scenes.active?.drawing?.strokes.isEmpty == false
            all.append(Entry(icon: .draw, label: "映像に描く", note: drawn ? "線を出しています" : "指で線を引く", on: drawn, action: leave(startDrawing)))
        }
        if live, model.isOn(.recording) {
            let on = status.isRecording
            all.append(Entry(icon: .record, label: "録画", note: on ? "録画中" : "切", on: on, state: on ? "入" : "切") { model.setRecording(!on) })
        }
        if live, status.broadcast != nil, let ads = status.ads, model.isOn(.ads) {
            var every: String?
            if case .every(let seconds) = ads.schedule { every = "\(seconds / 60)分ごと" }
            all.append(Entry(icon: .horn, label: "広告を入れる", note: every) { panel = .ads })
        }
        if model.isOn(.externalCamera) { all.append(Entry(icon: .web, label: "外部カメラ") { open(.externalCamera) }) }
        if model.isOn(.screenShare) { all.append(Entry(icon: .portrait, label: "画面の配信") { open(.screenShare) }) }
        if model.canUseCompanion { all.append(Entry(icon: .remote, label: "リモコン") { open(.companion) }) }
        if live, status.broadcast != nil { all.append(Entry(icon: .edit, label: "題と公開範囲") { panel = .broadcast }) }
        if live, status.broadcast?.liveChatId != nil {
            all.append(Entry(icon: .manage, label: "コメントの管理", note: model.suspects.isEmpty ? nil : "迷惑かも \(model.suspects.count)件") { open(.restrictions) })
        }
        return all
    }
}

private struct Entry {
    let icon: AppIcon
    let label: String
    var note: String?
    var on = false
    var state = ""
    let action: () -> Void
}

private struct EntryCell: View {
    let entry: Entry
    let divided: Bool

    var body: some View {
        let color = entry.on ? Paint.buttonText : .text
        Button(action: entry.action) {
            HStack(spacing: 12) {
                LineIcon(entry.icon)
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.label).textStyle(.row)
                    if let note = entry.note { Words(note, .small).foregroundStyle(entry.on ? color : .text2) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .foregroundStyle(color)
            .padding(.horizontal, Space.edge)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 60, maxHeight: .infinity, alignment: .leading)
            .background(entry.on ? Paint.button : .clear)
            .overlay(alignment: .leading) { if divided { Paint.groove.frame(width: Space.hairline) } }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry.label)
        .accessibilityValue(entry.state.isEmpty ? entry.note ?? "" : entry.state)
        .accessibilityAddTraits(.isButton)
    }
}

/// 場面の切り替え。配信中も1回で替わる。
private struct SceneStrip: View {
    let onEdit: () -> Void

    @Environment(AppModel.self) private var model
    @TextScale private var scale

    var body: some View {
        let scenes = model.scenes
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("場面").textStyle(.button)
                Text("押すと、すぐ切り替わります").textStyle(.small).padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onEdit) {
                    HStack(spacing: 5) {
                        LineIcon(.edit, size: 20)
                        Text("直す").textStyle(.row).fixedSize()
                    }
                    .padding(.horizontal, Space.edge)
                    .frame(minHeight: Space.touch)
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("場面を直す")
            }
            .padding(.leading, Space.edge)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(scenes.scenes.filter { $0.orientation == scenes.active?.orientation }, id: \.id) { scene in
                        let on = scene.id == scenes.activeSceneId
                        Button { model.selectScene(scene.id) } label: {
                            VStack(spacing: 4) {
                                SceneCanvas(scene: scene)
                                    .padding(on ? 4 : 1)
                                    .overlay { if on { Color.clear.markFrame() } else { Rectangle().strokeBorder(Paint.text, lineWidth: 1) } }
                                    .frame(height: 88)
                                Text(scene.name).textStyle(.label).lineLimit(2).multilineTextAlignment(.center)
                            }
                            .frame(width: 72 * min(max(scale, 1), 1.75))
                            .contentShape(.rect)
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(scene.name)
                        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.horizontal, Space.edge)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.bottom, 8)
        .background(Paint.panel)
        .onYellow()
        .padding(.horizontal, -Space.edge)
    }
}

/// 盤面の頭の黄色い帯。絵は字の左に置き、押す所には重ねない。
struct YellowHead: View {
    let art: Art
    let text: String

    @TextScale private var scale

    var body: some View {
        HStack(spacing: 10) {
            if scale < stackedScale { ArtImage(art).frame(width: 100, height: 100).padding(4) }
            Text(text).textStyle(.row).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, scale < stackedScale ? 0 : Space.edge)
        .padding(.trailing, Space.edge)
        .background(Paint.panel)
        .onYellow()
        .padding(.horizontal, -Space.edge)
    }
}

/// 話した言葉の字幕（F-21）。使えない端末では何も出さない。
private struct CaptionsRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isOn(.captions), model.capabilities.captions {
            SwitchRow(title: "字幕", note: note, isOn: isOn) { on in
                Task {
                    if on, await !Permissions.requestSpeech() { return model.say("端末の設定で、音声認識を許可してください") }
                    model.changeScenes { try $0.changingActive { try $0.withCaptions(on) } }
                }
            }
        }
    }

    private var isOn: Bool { model.scenes.active?.captions?.visible == true }

    private var note: String {
        model.status.captions == .unavailable && isOn
            ? "聞き取れなくなったので止めました。入れ直すと、もう一度試します" : "話した言葉を、いまの場面に出します"
    }
}
