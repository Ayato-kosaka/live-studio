import LiveApp
import LiveCore
import SwiftUI

struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Boot.self) private var boot
    @State private var enteringKey = false
    @State private var forgetting = false
    @State private var erasing = false
    @State private var resetting = false
    @State private var signingOut = false

    private var settings: AppSettings { model.settings }

    var body: some View {
        List {
            Section("配信先") { destination }.listRowBackground(Palette.surface)
            Section {
                quality
            } header: { Text("画質") } footer: {
                Text(model.status.isOnAir ? "配信中は変えられません。" : "熱くなったときや回線が細いときは、この画質から自動で下げて配信を続けます。")
            }
            .listRowBackground(Palette.surface)
            .disabled(model.status.isOnAir)
            if model.isOn(.personalization) { Section { learning }.listRowBackground(Palette.surface) }
            if model.isOn(.recording) { Section("録画") { recording }.listRowBackground(Palette.surface) }
            Section("配信中") { live }.listRowBackground(Palette.surface)
            Section("このアプリ") { about }.listRowBackground(Palette.surface)
            Section {
                data
            } header: { Text("この端末のデータ") } footer: {
                Text(model.canDeleteData ? "YouTube にある動画とコメントは消えません。" : "配信中は消せません。")
            }
            .listRowBackground(Palette.surface)
            .disabled(!model.canDeleteData)
        }
        .page("設定")
        .task { model.loadProfile() }
        .sheet(isPresented: $enteringKey) {
            Panel(title: "配信キー", onClose: { enteringKey = false }) { StreamKeySection { enteringKey = false } }.presentationDetents([.medium, .large])
        }
        .alert("学んだ内容を消しますか", isPresented: $resetting) {
            Button("消す", role: .destructive) { model.resetProfile() }
            Button("やめる", role: .cancel) {}
        } message: { Text("次の配信から、設定したとおりの画質で始めます。") }
        .alert("ログアウトしますか", isPresented: $signingOut) {
            Button("ログアウト", role: .destructive) { model.signOut() }
            Button("やめる", role: .cancel) {}
        } message: { Text("このアプリへの許可も取り消し、YouTube から受け取った記録を消します。") }
        .alert("YouTube から受け取った記録を消しますか", isPresented: $forgetting) {
            Button("消す", role: .destructive) { model.deleteYouTubeData() }
            Button("やめる", role: .cancel) {}
        } message: { Text("過去の配信の投げ銭・見ている人の数・コメントの数が消えます。配信した時間と回線の記録は残ります。") }
        .alert("この端末のデータを消しますか", isPresented: $erasing) {
            Button("すべて消す", role: .destructive) { eraseEverything() }
            Button("やめる", role: .cancel) {}
        } message: { Text("設定・場面・素材・配信キー・過去の配信・このアプリに残っている録画を消し、ログアウトします。元に戻せません。") }
    }

    @ViewBuilder
    private var data: some View {
        if model.canUseAccount || model.canReadPublicChat {
            row("YouTube から受け取った記録を消す", icon: "clock.badge.xmark") { forgetting = true }
        }
        row("この端末のデータを消す", icon: "trash") { erasing = true }
    }

    private func eraseEverything() {
        let model = model
        Task {
            if await boot.deleteEverything() { boot.model?.say("この端末のデータを消しました") } else { model.say("消せませんでした") }
        }
    }

    @ViewBuilder
    private var destination: some View {
        if model.canSignIn {
            if model.auth == .signedIn {
                row("YouTube からログアウト", icon: "person.crop.circle", value: model.account.channel?.title) { signingOut = true }
            } else {
                row("YouTube にログイン", icon: "person.crop.circle") { model.signIn() }
            }
        }
        row("配信キー", icon: "key.fill", value: model.hasKey ? "保存してあります" : "まだありません") { enteringKey = true }
    }

    @ViewBuilder
    private var quality: some View {
        let (now, able) = (settings.quality, model.capabilities)
        // この端末で始められない組と、止めてある組は出さない。
        let high = model.isOn(.highQuality)
        let resolutions = [Resolution.p480, .p720, .p1080, .p1440].filter { $0 == now.resolution || ($0 <= able.maxResolution && (high || $0 <= .p1080)) }
        Picker("解像度", selection: Binding(get: { now.resolution }, set: { model.setQuality(resolution: $0, fps: now.fps) })) {
            ForEach(resolutions, id: \.self) { Text(resolutionText($0)).tag($0) }
        }
        if (able.maxFps >= 60 && high) || now.fps > 30 {
            Picker("コマ数", selection: Binding(get: { now.fps }, set: { model.setQuality(resolution: now.resolution, fps: $0) })) {
                ForEach([30, 60], id: \.self) { Text("\($0)コマ").tag($0) }
            }
        }
        Picker("ビットレート", selection: Binding(get: { now.videoBitrateKbps }, set: { model.setBitrate($0) })) {
            let choices = AppSettings.bitrateChoices(for: now)
            ForEach(choices.contains(now.videoBitrateKbps) ? choices : (choices + [now.videoBitrateKbps]).sorted(), id: \.self) { kbps in
                Text(speedText(kbps: kbps) + (kbps == AppSettings.defaultBitrateKbps(now.resolution, fps: now.fps) ? "（おすすめ）" : "")).tag(kbps)
            }
        }
        if model.isOn(.hevc), able.hevc {
            picker("圧縮の方式", \.hevc, [false, true]) { $0 ? "HEVC" : "H.264（おすすめ）" }
        }
        picker("キーフレームの間隔", \.keyFrameSec, AppSettings.keyFrameSeconds) { $0 == 2 ? "2秒（おすすめ）" : "\($0)秒" }
        picker("配信を遅らせる", \.delaySec, AppSettings.delaySeconds) { delayText(seconds: $0) }
    }

    @ViewBuilder
    private var learning: some View {
        SwitchRow(
            title: "いつもの配信に合わせる", note: "熱や回線の実績から、始めるときの画質を決めます。この端末の中だけで行います",
            isOn: model.profile?.enabled == true, onChange: model.setPersonalize
        )
        .disabled(model.profile == nil)
        if let count = model.profile?.outcomes.count, count > 0 { row("学んだ内容を消す", value: "\(count)回ぶん") { resetting = true } }
    }

    @ViewBuilder
    private var recording: some View {
        SwitchRow(title: "配信と同時に録画する", note: "この端末に保存します", isOn: settings.autoRecord) { on in model.change { $0.autoRecord = on } }
        picker("ファイルを分ける長さ", \.recordSplitMinutes, AppSettings.splitMinutes) { "\($0)分" }.disabled(model.status.isOnAir)
    }

    @ViewBuilder
    private var live: some View {
        SwitchRow(title: "通話中はマイクを切る", note: "話した内容が配信に入らないようにします", isOn: settings.muteDuringCalls) { on in
            model.change { $0.muteDuringCalls = on }
        }
        picker("自動で省電力表示にする", \.dimAfterMinutes, AppSettings.dimMinutes, dimText)
        if model.canSignIn || model.canReadPublicChat { picker("コメントの字の大きさ", \.commentScale, AppSettings.commentScales, scaleText) }
    }

    @ViewBuilder
    private var about: some View {
        row("素材", icon: "photo.on.rectangle", opens: true) { model.open(.assets) }
        if !model.status.isOnAir, model.canUseCompanion {
            row("リモコンとして使う", icon: "slider.horizontal.3", value: nil, opens: true) { model.open(.companionRemote) }
                .accessibilityHint("別の端末の配信を、この端末で操作します")
        }
        row("過去の配信", icon: "clock.arrow.circlepath", opens: true) { model.open(.recaps) }
        row("お知らせ", icon: "megaphone.fill", value: model.hasNews ? "新着" : nil, opens: true) { model.open(.notices) }
        row("要望を送る", icon: "bubble.left.and.exclamationmark.bubble.right", opens: true) { model.open(.feedback) }
        row("使っている部品", icon: "info.circle", opens: true) { model.open(.licenses) }
        LegalRows()
        LabeledContent("版", value: model.services.app.version)
        if model.canSignIn || model.canReadPublicChat { DevelopedWithYouTube() }
    }

    private func picker<Value: Hashable & Sendable>(
        _ title: String, _ path: WritableKeyPath<AppSettings, Value> & Sendable, _ options: [Value], _ label: @escaping (Value) -> String
    ) -> some View {
        let now = settings[keyPath: path]
        return Picker(title, selection: Binding(get: { now }, set: { value in model.change { $0[keyPath: path] = value } })) {
            // 前の版で選んだ値が選べなくなっていても、いまの値を見せる。
            ForEach(options.contains(now) ? options : options + [now], id: \.self) { Text(label($0)).tag($0) }
        }
    }

    private func row(_ title: String, icon: String? = nil, value: String? = nil, opens: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let icon { Image(systemName: icon).foregroundStyle(Palette.textMuted).frame(width: 26).accessibilityHidden(true) }
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                if let value { Text(value).foregroundStyle(Palette.textMuted).lineLimit(1) }
                if opens { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.outline).accessibilityHidden(true) }
            }
            .contentShape(.rect)
        }
        .foregroundStyle(Palette.text)
    }
}

/// お知らせ（F-15）。
struct NoticesScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let notices = model.remote.notices
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if model.hasUpdate { NoticeBar(text: "新しい版があります。App Store から更新してください。", tone: .info) }
                ForEach(notices) { notice in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(notice.date.replacingOccurrences(of: "-", with: "/")).font(.caption).foregroundStyle(Palette.textMuted)
                        Text(notice.title).font(.headline)
                        if !notice.body.allSatisfy(\.isWhitespace) { Text(notice.body).font(.subheadline) }
                        if let text = notice.url, text.hasPrefix("https://"), let url = URL(string: text) {
                            Link(destination: url) { SecondaryLabel(title: "くわしく見る", icon: "arrow.up.right.square") }.padding(.top, 6)
                        }
                    }
                    .card()
                }
            }
            .padding(20)
        }
        .overlay { if notices.isEmpty, !model.hasUpdate { EmptyState(icon: "megaphone", title: "お知らせはありません") } }
        .page("お知らせ")
        .task(id: notices.map(\.id)) { if !notices.isEmpty { model.markNoticesRead() } }
    }
}

/// 要望を送る（F-15）。付ける中身を、送る前に全部見せる。
struct FeedbackScreen: View {
    @Environment(AppModel.self) private var model
    @State private var kind = FeedbackKind.request
    @State private var text = ""
    @State private var withDevice = true
    @State private var sending = false

    private var device: String { "\(model.services.app.deviceModel) / \(model.services.app.osVersion)" }

    private var feedback: Feedback {
        Feedback(
            kind: kind, text: text.trimmingCharacters(in: .whitespacesAndNewlines), appVersion: model.services.app.version, device: withDevice ? device : nil
        )
    }

    var body: some View {
        let blank = text.allSatisfy(\.isWhitespace)
        ScrollView {
            VStack(spacing: 14) {
                Choice(options: FeedbackKind.allCases, selected: kind, label: \.label) { kind = $0 }
                TextField(kind == .problem ? "何をしたときに、どうなったか" : "ほしい機能や、変えてほしいところ", text: $text, axis: .vertical)
                    .lineLimit(6...14)
                    .field()
                    .onChange(of: text) {
                        let kept = LiveApp.clipped(text, to: Feedback.maxLength)
                        if kept != text { text = kept }
                    }
                SwitchRow(title: "端末の名前を付ける", note: "\(device) / 版 \(model.services.app.version)", isOn: withDevice) { withDevice = $0 }
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            Group {
                if model.services.feedback.sendsDirectly {
                    PrimaryButton(title: sending ? "送っています" : "送る", icon: "paperplane.fill", action: send).disabled(blank || sending)
                } else {
                    ShareLink(item: feedback.asText) { SecondaryLabel(title: "送り先を選ぶ", icon: "square.and.arrow.up", color: Palette.accent) }
                        .buttonStyle(.plain)
                        .disabled(blank)
                }
            }
            .padding(20)
        }
        .page("要望を送る")
    }

    private func send() {
        sending = true
        Task {
            let sent = await model.send(feedback)
            sending = false
            model.say(sent ? "送りました" : "送れませんでした。回線を確かめてください")
            if sent { model.back() }
        }
    }
}

/// アプリに入っている部品。正本は `NOTICE.md`。
struct LicensesScreen: View {
    private struct Part: Identifiable {
        let name, license, url: String
        var id: String { name }
    }

    private static let parts = [
        Part(name: "LiteRT（顔の点を読む）", license: "Apache License 2.0。中に Eigen を含む", url: "https://github.com/google-ai-edge/LiteRT"),
        Part(name: "Eigen（LiteRT の中）", license: "Mozilla Public License 2.0。変えずに使っています。ソースはここから", url: "https://gitlab.com/libeigen/eigen"),
        Part(name: "MediaPipe（顔のモデル）", license: "Apache License 2.0", url: "https://github.com/google-ai-edge/mediapipe"),
    ]

    var body: some View {
        List(Self.parts) { part in
            Link(destination: URL(string: part.url)!) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(part.name).foregroundStyle(Palette.text)
                    Text(part.license).font(.subheadline).foregroundStyle(Palette.textMuted)
                }
            }
            .listRowBackground(Palette.surface)
        }
        .page("使っている部品")
    }
}
