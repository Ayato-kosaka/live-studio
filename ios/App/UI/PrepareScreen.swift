import LiveApp
import LiveCore
import LiveMediaCore
import SwiftUI

enum PanelKind: String, Identifiable {
    case destination
    case scenes
    case effects
    case more
    case camera
    case sound
    case reactions
    case ads
    case status
    case end
    case broadcast
    case publicChat

    var id: String { rawValue }
}

/// 配信前の準備。映りを見ながら、足りないものだけを埋めて始める。
struct PrepareScreen: View {
    let showsPreview: Bool

    @Environment(AppModel.self) private var model
    @State private var panel: PanelKind?

    var body: some View {
        StageLayout(showsPreview: showsPreview) { sideways in
            VStack(spacing: 8) {
                HStack {
                    RoundIcon(icon: "gearshape.fill", label: "設定", badge: model.hasNews) { model.open(.settings) }
                    Spacer()
                    DevicePills(device: model.device)
                }
                Spacer()
                // 知らせが長くなっても、倍率のボタンに重ならないように上へ積む。
                if !model.status.camera.off, let camera = model.activeCamera {
                    ZoomSteps(camera: camera).frame(maxWidth: .infinity, alignment: .trailing)
                }
                notice
                if let notice = insetNotice(model.status) { NoticeView(notice: notice, nowMs: model.nowMs) { _ in } }
                if !sideways { tools }
            }
            .padding(12)
        } controls: { sideways in
            VStack(spacing: 10) {
                if sideways { tools }
                destinationSummary
                PrimaryButton(
                    title: model.canStart ? "配信を始める" : "配信先を決める", icon: model.canStart ? "video.fill" : nil,
                    color: model.canStart ? Palette.live : Palette.accent
                ) { if !model.start() { panel = .destination } }
                    .accessibilityIdentifier("start")
                if model.canStart, model.destination == .account { UploadNotice(button: "配信を始める") }
            }
            .padding(sideways ? 10 : 14)
            .frame(width: sideways ? 280 : nil)
        }
        .panel(item: $panel) { kind in PanelContent(kind: kind, panel: $panel) }
        .alert("前の配信が途中で止まっています", isPresented: Binding(get: { model.interrupted != nil }, set: { _ in }), presenting: model.interrupted) { _ in
            Button("続きから配信") { model.continueInterrupted() }
            Button("続けない", role: .cancel) { model.discardInterrupted() }
        } message: { session in
            Text([session.title, "\(dateTimeText(epochMs: session.startedAtEpochMs)) から"].filter { !$0.isEmpty }.joined(separator: "\n"))
        }
        .alert(
            model.status.startFailure?.guidance.title ?? "", isPresented: Binding(get: { model.status.startFailure != nil }, set: { _ in }),
            presenting: model.status.startFailure
        ) { _ in
            Button("配信先を見る") {
                model.dismissStartFailure()
                panel = .destination
            }
            Button("閉じる", role: .cancel) { model.dismissStartFailure() }
        } message: { Text($0.guidance.body) }
    }

    @ViewBuilder
    private var notice: some View {
        if let notice = prepareNotice(status: model.status, device: model.device, settings: model.settings, suggestion: model.suggestion) {
            NoticeView(notice: notice, nowMs: model.nowMs) { action in
                switch action {
                case .retryPreview: model.openPreview()
                case .useOwnSettings: model.useOwnSettings()
                case .showCamera: model.setCameraOff(false)
                default: break
                }
            }
        }
    }

    private var tools: some View {
        let portrait = model.settings.orientation == .portrait
        return HStack(spacing: 2) {
            ToolButton(icon: portrait ? "rectangle.portrait" : "rectangle", label: orientationText(model.settings.orientation), state: "配信の向き") {
                model.setOrientation(portrait ? .landscape : .portrait)
            }
            ToolButton(icon: "arrow.triangle.2.circlepath.camera", label: "切替", state: "カメラの前後") { model.flipCamera() }
            ToolButton(icon: "square.on.square", label: "場面", state: model.scenes.active?.name) { panel = .scenes }
            if model.isOn(.beauty) {
                ToolButton(icon: "wand.and.stars", label: "補正", active: !model.settings.effects.isNeutral, state: model.settings.effects.isNeutral ? "切" : "入") {
                    panel = .effects
                }
            }
            ToolButton(icon: "ellipsis", label: "ほか", state: model.status.camera.torch ? "ライトが点いています" : nil) { panel = .more }
        }
        .padding(4)
        .background(Palette.scrim, in: .rect(cornerRadius: 20))
    }

    /// どこへ・どの名前で配信するか。
    private var destinationSummary: some View {
        let (title, detail) = summary
        return Button { panel = .destination } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).lineLimit(1)
                    Text(detail).font(.subheadline).foregroundStyle(Palette.textMuted).lineLimit(2)
                }
                Spacer()
                Image(systemName: "pencil").foregroundStyle(Palette.textMuted).accessibilityHidden(true)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("配信先を変える")
    }

    private var summary: (String, String) {
        let settings = model.settings
        switch model.destination {
        case .streamKey where model.hasKey: return ("配信キーで配信", "題と公開範囲は YouTube で決めます")
        case .streamKey: return ("配信先がまだありません", "YouTube の配信キーを入れます")
        case .account where model.auth == .signedOut: return ("配信先がまだありません", "YouTube にログインします")
        case .account where model.auth != .signedIn: return ("ログインが切れています", "もう一度ログインしてください")
        case .account where settings.title.allSatisfy(\.isWhitespace): return ("題がまだありません", privacyText(settings.privacy))
        case .account: return (settings.title, [model.account.channel?.title, privacyText(settings.privacy)].compactMap(\.self).joined(separator: "・"))
        }
    }
}
