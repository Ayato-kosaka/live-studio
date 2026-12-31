import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// たまに使う操作。よく使う順に並べ、どれも1回で開くか入切できる。
struct MorePanel: View {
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
        BottomPanel(title: "ほか", onClose: close) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 6) { tiles }
            CaptionsRow()
            if live, status.broadcast == nil, model.canReadPublicChat {
                SecondaryButton(title: status.publicLive == nil ? "配信の URL からコメントを読む" : "読んでいる配信", icon: .comment) { panel = .publicChat }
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
            ToolButton(icon: .comment, label: "コメント", lines: 2) { open(.comments) }.accessibilityLabel("コメントの一覧")
        }
        if live, model.isOn(.recording) {
            let on = status.isRecording
            ToolButton(icon: .record, label: on ? "録画中" : "録画", active: on, state: on ? "入" : "切", lines: 2) { model.setRecording(!on) }
        }
        ToolButton(icon: .camera, label: "カメラ", active: status.camera.isManual, lines: 2) { panel = .camera }
        ToolButton(icon: .speaker, label: "音", lines: 2) { panel = .sound }
        ToolButton(icon: .cameraOff, label: "隠す", active: status.camera.off, state: status.camera.off ? "カメラを隠しています" : "カメラを映しています", lines: 2) {
            model.setCameraOff(!status.camera.off)
        }
        if live, model.isOn(.motion) { ToolButton(icon: .spark, label: "演出", lines: 2) { panel = .reactions } }
        if let startDrawing, model.isOn(.drawing) {
            ToolButton(icon: .draw, label: "描く", active: model.scenes.active?.drawing?.strokes.isEmpty == false, lines: 2) {
                close()
                startDrawing()
            }
        }
        if live, status.broadcast != nil, status.ads != nil, model.isOn(.ads) { ToolButton(icon: .horn, label: "広告", lines: 2) { panel = .ads } }
        if model.isOn(.externalCamera) { ToolButton(icon: .web, label: "外部カメラ", lines: 2) { open(.externalCamera) } }
        if model.isOn(.screenShare) { ToolButton(icon: .portrait, label: "画面の配信", lines: 2) { open(.screenShare) } }
        if model.canUseCompanion { ToolButton(icon: .sliders, label: "リモコン", lines: 2) { open(.companion) } }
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
