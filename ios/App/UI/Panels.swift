import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 準備と配信中の、下から出す板の中身。
struct PanelContent: View {
    let kind: PanelKind
    @Binding var panel: PanelKind?
    /// 配信中だけ渡す。
    var startDrawing: (() -> Void)?

    private func close() { panel = nil }

    var body: some View {
        switch kind {
        case .destination: DestinationPanel(onClose: close)
        case .scenes: ScenePanel(onClose: close)
        case .effects: EffectsPanel(onClose: close)
        case .more: MorePanel(panel: $panel, startDrawing: startDrawing)
        case .camera: CameraPanel(onClose: close)
        case .sound: SoundPanel(onClose: close)
        case .reactions: ReactionPanel(onClose: close)
        case .ads: AdsPanel(onClose: close)
        case .status: StatusPanel(onClose: close)
        case .end: EndPanel(onClose: close)
        case .broadcast: BroadcastPanel(onClose: close)
        case .publicChat: PublicChatPanel(onClose: close)
        }
    }
}

let maxTitle = 100

// MARK: 配信先（F-02）

/// 配信先・題・公開範囲。ログインの設定が無い版では、配信キーだけを出す。
struct DestinationPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        Panel(title: "配信先", onClose: onClose) {
            if model.canUseAccount {
                Choice(options: [Destination.account, .streamKey], selected: model.destination, label: { $0 == .account ? "YouTube にログイン" : "配信キー" }) { choice in
                    model.change { $0.destination = choice }
                }
            }
            if model.destination == .account { AccountSection(onClose: onClose) } else { StreamKeySection(onClose: onClose) }
        }
    }
}

struct StreamKeySection: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var editing = false
    @State private var key = ""
    @State private var wrong = false

    var body: some View {
        if model.hasKey, !editing {
            HStack(spacing: 12) {
                Image(systemName: "checkmark").foregroundStyle(Palette.good)
                Text("配信キーを保存してあります").frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                SecondaryButton(title: "入れ直す") { editing = true }
                SecondaryButton(title: "消す", color: Palette.danger) { model.deleteStreamKey() }
            }
        } else {
            Note(text: "YouTube Studio の「ライブ配信」にある配信キーを貼り付けてください。")
            SecureField("配信キー", text: $key)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .field()
                .accessibilityIdentifier("streamKey")
                .onChange(of: key) { wrong = false }
                // 途中で閉じても、入れかけのキーを残さない。
                .onDisappear { key = "" }
            if wrong { Note(text: "配信キーの形ではありません。もう一度写してください。", color: Palette.danger) }
            PrimaryButton(title: "保存する") {
                Task { if await model.saveStreamKey(key) { onClose() } else { wrong = true } }
            }
            .disabled(key.allSatisfy(\.isWhitespace))
            Note(text: "キーは暗号にして、この端末だけに保存します。ほかの人に見せないでください。")
        }
    }
}

private struct AccountSection: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var title = ""

    var body: some View {
        if model.auth != .signedIn {
            Note(text: "ログインすると、題と公開範囲を決めて始められます。コメントもこのアプリで読めます。")
            PrimaryButton(title: "Google でログイン") { model.signIn() }
        } else {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle").foregroundStyle(Palette.textMuted).accessibilityHidden(true)
                Text(model.account.channel?.title ?? (model.account.loading ? "読み込んでいます" : "YouTube"))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("切り替える") { model.signIn(switching: true) }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                Button { model.refreshAccount() } label: { Image(systemName: "arrow.clockwise").frame(width: 44, height: 44) }
                    .accessibilityLabel("読み直す")
            }
            if let problem = model.account.problem { NoticeBar(text: problem) }
            if !model.account.active.isEmpty { activeBroadcasts }
            TextField("題", text: $title)
                .field()
                .accessibilityIdentifier("title")
                .onAppear { title = model.settings.title }
                .onChange(of: title) {
                    let kept = oneLine(title, maxTitle)
                    if kept != title { title = kept }
                    if kept != model.settings.title { model.change { $0.title = kept } }
                }
            Text("\(title.utf16.count) / \(maxTitle)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Palette.textMuted)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Choice(options: Privacy.allCases, selected: model.settings.privacy, label: privacyText) { choice in model.change { $0.privacy = choice } }
            KidsChoice()
            HStack(spacing: 10) {
                SecondaryButton(title: "くわしい設定", icon: "slider.horizontal.3") { open(.setup) }
                SecondaryButton(title: "予約", icon: "calendar") { open(.reservations) }
            }
            PrimaryButton(title: "決める", action: onClose)
                .disabled(title.allSatisfy(\.isWhitespace) || model.settings.madeForKids == nil)
        }
    }

    private func open(_ screen: AppScreen) {
        onClose()
        model.open(screen)
    }

    @ViewBuilder
    private var activeBroadcasts: some View {
        SectionLabel(title: "いま配信中の枠")
        ForEach(model.account.active) { broadcast in
            LabeledAction(label: broadcast.title, value: broadcast.autoStop ? "映像が途切れると終わる設定です" : privacyText(broadcast.privacy)) {
                SecondaryButton(title: "続きから") {
                    onClose()
                    model.start(broadcast)
                }
            }
        }
        SectionLabel(title: "新しい配信")
    }
}

/// YouTube が必ず答えさせる問い。選ぶまでは、どちらも選ばれていない。
struct KidsChoice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("子ども向けの内容ですか").font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
        Choice(options: [false, true], selected: model.settings.madeForKids, label: { $0 ? "子ども向け" : "子ども向けではない" }) { choice in
            model.change { $0.madeForKids = choice }
        }
    }
}

// MARK: 場面（F-06）と補正（F-05）

/// 場面の切り替え。配信中も1回で替わる。
private struct ScenePanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        let scenes = model.scenes
        Panel(title: "場面", onClose: onClose) {
            FlowLayout {
                ForEach(scenes.scenes.filter { $0.orientation == scenes.active?.orientation }, id: \.id) { scene in
                    ChoiceChip(title: scene.name, selected: scene.id == scenes.activeSceneId) { model.selectScene(scene.id) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.isOn(.dualCamera) {
                let together = model.capabilities.frontAndBackTogether
                SwitchRow(
                    title: "もう1つのカメラを小窓で映す", note: together ? nil : "この端末では使えません。「切替」で前と後ろを入れ替えられます",
                    isOn: together && scenes.active?.pip?.visible == true
                ) { on in model.changeScenes { try $0.changingActive { try $0.withPip(on) } } }
                    .disabled(!together)
                if together, let scene = scenes.active, let pip = scene.pip, pip.visible { InsetSettings(pip: pip, orientation: scene.orientation) }
            }
            HStack(spacing: 10) {
                SecondaryButton(title: "編集", icon: "pencil") {
                    onClose()
                    if let scene = scenes.active { model.edit(scene) }
                }
                SecondaryButton(title: "一覧", icon: "square.grid.2x2") {
                    onClose()
                    model.open(.scenes)
                }
            }
        }
    }
}

/// 美肌と色。動かしているあいだも、映像にそのまま出る。
private struct EffectsPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var effects = EffectSettings()

    var body: some View {
        Panel(title: "補正", onClose: onClose) {
            FlowLayout {
                ChoiceChip(title: "なし", selected: effects.isNeutral) { save(EffectSettings()) }
                ForEach(model.remote.presets, id: \.name) { preset in
                    ChoiceChip(title: preset.name, selected: effects.preset == preset.name) { save(preset.effects) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            slider("美肌", effects.smoothing, 0...1) { with(smoothing: $0) }
            slider("明るさ", effects.brightness) { with(brightness: $0) }
            slider("くっきり", effects.contrast) { with(contrast: $0) }
            slider("鮮やかさ", effects.saturation) { with(saturation: $0) }
            slider("色のあたたかさ", effects.warmth) { with(warmth: $0) }
        }
        .onAppear { effects = model.settings.effects }
    }

    private func save(_ next: EffectSettings) {
        effects = next
        model.setEffects(next)
    }

    private func slider(_ label: String, _ value: Float, _ range: ClosedRange<Float> = -1...1, _ change: @escaping (Float) -> EffectSettings) -> some View {
        LabeledSlider(label: label, value: value, range: range, snapsToZero: 0.04, text: signedText) {
            effects = change($0)
            model.showEffects(effects)
        } onEnd: {
            model.setEffects(effects)
        }
    }

    private func with(
        smoothing: Float? = nil, brightness: Float? = nil, contrast: Float? = nil, saturation: Float? = nil, warmth: Float? = nil
    ) -> EffectSettings {
        .clamped(
            smoothing: smoothing ?? effects.smoothing, brightness: brightness ?? effects.brightness, contrast: contrast ?? effects.contrast,
            saturation: saturation ?? effects.saturation, warmth: warmth ?? effects.warmth, preset: nil
        )
    }
}

// MARK: ほか

/// たまに使う操作。よく使う順に並べ、どれも1回で開くか入切できる。
private struct MorePanel: View {
    @Binding var panel: PanelKind?
    let startDrawing: (() -> Void)?

    @Environment(AppModel.self) private var model

    private func close() { panel = nil }

    private func open(_ screen: AppScreen) {
        close()
        model.open(screen)
    }

    var body: some View {
        let status = model.status
        let live = status.stage == .live
        Panel(title: "ほか", onClose: close) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 6) { tiles }
            CaptionsRow()
            if live, status.broadcast == nil, model.canReadPublicChat {
                SecondaryButton(title: status.publicLive == nil ? "配信の URL からコメントを読む" : "読んでいる配信", icon: "text.bubble") { panel = .publicChat }
            }
            if live, model.isReadingChat {
                SwitchRow(title: "この画面にコメントを重ねる", note: "配信には出ません", isOn: model.settings.showComments) { on in
                    model.change { $0.showComments = on }
                }
            }
        }
    }

    @ViewBuilder
    private var tiles: some View {
        let status = model.status
        let live = status.stage == .live
        if live, model.isReadingChat {
            ToolButton(icon: "text.bubble", label: "コメント") { open(.comments) }.accessibilityLabel("コメントの一覧")
        }
        if live, model.isOn(.recording) {
            let on = status.isRecording
            ToolButton(icon: "record.circle", label: on ? "録画中" : "録画", alert: on, state: on ? "入" : "切") { model.setRecording(!on) }
        }
        ToolButton(icon: "video.fill", label: "カメラ", active: status.camera.isManual) { panel = .camera }
        ToolButton(icon: "speaker.wave.2.fill", label: "音") { panel = .sound }
        ToolButton(icon: "video.slash.fill", label: "隠す", active: status.camera.off, state: status.camera.off ? "カメラを隠しています" : "カメラを映しています") {
            model.setCameraOff(!status.camera.off)
        }
        if live, model.isOn(.motion) { ToolButton(icon: "party.popper.fill", label: "演出") { panel = .reactions } }
        if let startDrawing, model.isOn(.drawing) {
            ToolButton(icon: "scribble", label: "描く", active: model.scenes.active?.drawing?.strokes.isEmpty == false) {
                close()
                startDrawing()
            }
        }
        if live, status.broadcast != nil, status.ads != nil, model.isOn(.ads) { ToolButton(icon: "megaphone.fill", label: "広告") { panel = .ads } }
        if model.isOn(.externalCamera) { ToolButton(icon: "web.camera", label: "外部カメラ") { open(.externalCamera) } }
        if model.isOn(.screenShare) { ToolButton(icon: "iphone", label: "画面の配信") { open(.screenShare) } }
        if model.canUseCompanion { ToolButton(icon: "slider.horizontal.3", label: "リモコン") { open(.companion) } }
    }
}

extension CameraControls {
    /// 手で決めているものがあるか。
    var isManual: Bool { exposureEv != 0 || focus != nil || iso != nil || shutterSec != nil || whiteBalanceK != nil }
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

/// カメラの操作（F-28）。この端末のカメラでできないものは出さない。
private struct CameraPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var choosing = false

    var body: some View {
        let status = model.status
        Panel(title: "カメラ", onClose: onClose) {
            if status.camera.isManual {
                SecondaryButton(title: "自動に戻す", icon: "arrow.counterclockwise") { model.adjustCamera { $0 = $0.resettingManual() } }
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
            Text("この画面での映り").font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
            Choice(options: [false, true], selected: model.settings.fillPreview, label: { $0 ? "画面いっぱい" : "全体" }) { fill in
                model.change { $0.fillPreview = fill }
            }
        }
        .sheet(isPresented: $choosing) {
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
                label: "カメラの明るさ", value: controls.exposureEv, range: camera.minExposureEv...camera.maxExposureEv, snapsToZero: 0.1, text: exposureText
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
            Text("色合い").font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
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

/// 感情の効果（F-25）。続けて押せるように、押しても閉じない。
private struct ReactionPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        Panel(title: "演出", onClose: onClose) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(ReactionKind.allCases, id: \.self) { kind in
                    Button { model.react(kind) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: kind.symbol).font(.title2).foregroundStyle(Palette.accent)
                            Text(kind.label).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, minHeight: 84)
                        .background(Palette.surfaceHigh, in: .rect(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(kind.label)
                }
            }
        }
    }
}

// MARK: YouTube の操作

/// YouTube Studio の、その配信の管理画面。このアプリでできない操作はここへ送る。
func studioURL(_ broadcastId: String) -> URL { URL(string: "https://studio.youtube.com/video/\(broadcastId)/livestreaming") ?? URL(string: "https://studio.youtube.com/")! }

/// 広告（F-32）。使えるチャンネルだけに出す。
private struct AdsPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    /// 続けて押して、広告を重ねて入れないため。
    @State private var waiting = false

    var body: some View {
        Panel(title: "広告", onClose: onClose) {
            ActingChannel(broadcastTitle: model.status.broadcast?.title)
            if let ads = model.status.ads, let broadcast = model.status.broadcast {
                if ads.on { controls(ads) } else {
                    Note(text: "この配信では広告を切ってあります。")
                    Link(destination: studioURL(broadcast.id)) { SecondaryLabel(title: "YouTube Studio で変える", icon: "arrow.up.right.square") }
                }
            }
        }
    }

    @ViewBuilder
    private func controls(_ ads: AdStatus) -> some View {
        SecondaryButton(title: waiting ? "広告を入れました" : "いま広告を入れる", icon: "megaphone.fill") {
            waiting = true
            Task {
                guard await model.insertAd() else { return waiting = false }
                try? await Task.sleep(for: .seconds(120))
                waiting = false
            }
        }
        .disabled(waiting)
        Text("自動で入れる間隔").font(.subheadline).foregroundStyle(Palette.textMuted).frame(maxWidth: .infinity, alignment: .leading)
        FlowLayout {
            let choices = [AdSchedule.off] + adMinutes.map { .every(seconds: $0 * 60) }
            ForEach(choices, id: \.text) { schedule in
                ChoiceChip(title: schedule.text, selected: ads.schedule == schedule) { model.setAds(schedule) }
            }
            // Studio でほかの間隔や、おまかせを選んであるとき。
            if !choices.contains(ads.schedule) { ChoiceChip(title: ads.schedule.text, selected: true) {} }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 配信キーで配信しているときに、公開の配信の URL からコメントを読む（F-35）。
private struct PublicChatPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var url = ""
    @State private var problem: String?
    @State private var searching = false

    var body: some View {
        Panel(title: "コメントを読む", onClose: onClose) {
            if let live = model.status.publicLive {
                Text(live.title).frame(maxWidth: .infinity, alignment: .leading)
                Note(text: "この配信のコメントを読んでいます。")
                SecondaryButton(title: "読むのをやめる") {
                    model.stopPublicChat()
                    onClose()
                }
            } else {
                Note(text: "公開している配信の URL を入れると、ログインせずにコメントを読めます。")
                TextField("配信の URL", text: $url)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .field()
                    .onChange(of: url) { problem = nil }
                if let problem { Note(text: problem, color: Palette.danger) }
                PrimaryButton(title: searching ? "探しています" : "読む") {
                    searching = true
                    Task {
                        problem = await model.readPublicChat(url)
                        searching = false
                        if problem == nil { onClose() }
                    }
                }
                .disabled(searching || url.allSatisfy(\.isWhitespace))
            }
        }
    }
}

/// 配信中に、題と公開範囲を変える・URL を渡す。
private struct BroadcastPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var title = ""
    @State private var privacy = Privacy.unlisted

    var body: some View {
        Panel(title: "題と公開範囲", onClose: onClose) {
            if let broadcast = model.status.broadcast {
                TextField("題", text: $title).field().onChange(of: title) {
                    let kept = oneLine(title, maxTitle)
                    if kept != title { title = kept }
                }
                Choice(options: Privacy.allCases, selected: privacy, label: privacyText) { privacy = $0 }
                ActingChannel()
                PrimaryButton(title: "変える") {
                    model.updateBroadcast(title: title.trimmingCharacters(in: .whitespacesAndNewlines), privacy: privacy)
                    onClose()
                }
                .disabled(title.allSatisfy(\.isWhitespace) || (title == broadcast.title && privacy == broadcast.privacy))
                if let url = URL(string: broadcast.watchUrl) {
                    ShareLink(item: url) { SecondaryLabel(title: "視聴 URL を送る", icon: "square.and.arrow.up") }.buttonStyle(.plain)
                }
            }
        }
        .onAppear {
            title = model.status.broadcast?.title ?? ""
            privacy = model.status.broadcast?.privacy ?? .unlisted
        }
    }
}

/// 配信の状態の数字。
private struct StatusPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        let status = model.status
        Panel(title: "配信の状態", onClose: onClose) {
            if let quality = status.quality {
                fact("画質", "\(resolutionText(quality.resolution))・\(quality.fps)コマ", note: qualityNote(quality))
            }
            fact("送っている量", speedText(kbps: status.sentKbps), note: reconnects(status.publish))
            if status.delayMs > 0 { fact("遅らせている長さ", "\(status.delayMs / 1_000)秒") }
            if let percent = model.device.batteryPercent { fact("電池", "\(percent)%", note: model.device.charging == true ? "充電しています" : nil) }
            if case .on(_, let bytes, _, let remainingSec) = status.recording {
                fact("録画", sizeText(bytes: bytes), note: "あと約\(durationText(ms: remainingSec * 1_000))撮れます")
            }
        }
    }

    private func qualityNote(_ quality: QualityState) -> String? {
        if quality.limits.contains(.thermal) { "本体の熱に合わせて下げています。冷めると戻ります。" } else if quality.limits.contains(.network) {
            "回線に合わせて下げています。空くと戻ります。"
        } else { nil }
    }

    private func reconnects(_ state: PublishState) -> String? {
        if case .live(_, let count) = state, count > 0 { "この配信でつなぎ直した回数 \(count)" } else { nil }
    }

    private func fact(_ label: String, _ value: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).foregroundStyle(Palette.textMuted)
                Spacer()
                Text(value).font(.headline.monospacedDigit())
            }
            if let note { Note(text: note) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// 終える前の確かめ。
private struct EndPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    private func end(complete: Bool, rest: Bool) {
        onClose()
        model.end(completeBroadcast: complete, sendingRest: rest)
    }

    var body: some View {
        let status = model.status
        Panel(title: "配信を終えますか", onClose: onClose) {
            if let started = status.startedAtMs {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text("ここまで \(durationText(ms: model.nowMs - started))")
                        .foregroundStyle(Palette.textMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let broadcast = status.broadcast { ActingChannel(broadcastTitle: broadcast.title) }
            PrimaryButton(title: "配信を終える", color: Palette.live) { end(complete: true, rest: status.delayMs > 0) }
                .accessibilityIdentifier("endBroadcast")
            if status.delayMs > 0 {
                Note(text: "残りの\(status.delayMs / 1_000)秒を送ってから終わります。")
                SecondaryButton(title: "残りを送らずに終える") { end(complete: true, rest: false) }
            }
            if status.broadcast != nil {
                SecondaryButton(title: "この端末だけ止める") { end(complete: false, rest: false) }
                Note(text: "配信は残ります。別の端末の「続きから」で、同じ URL のまま続けられます。")
            }
            SecondaryButton(title: "配信を続ける", action: onClose)
        }
    }
}
