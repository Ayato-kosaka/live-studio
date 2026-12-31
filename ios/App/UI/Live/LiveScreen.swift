import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 配信中。よく使う操作は、下の帯から1回で届く。終了だけは離れた上の隅に置き、もう一度確かめる。
struct LiveScreen: View {
    let showsPreview: Bool

    @Environment(AppModel.self) private var model
    @State private var panel: PanelKind?
    @State private var dimmed = false
    @State private var pen: DrawingPen?
    /// 最後に触った時刻を10秒きざみにしたもの。触るたびに画面を作り直さない。
    @State private var lastTouch: Int64 = 0

    private var live: Bool { model.status.stage == .live }
    private var previewOff: Bool { model.status.quality?.preview == .off }

    var body: some View {
        ZStack {
            if dimmed, live {
                DimScreen { dimmed = false }
            } else {
                stage
            }
        }
        .task(id: DimKey(minutes: model.settings.dimAfterMinutes, touch: lastTouch, waits: live && panel == nil && pen == nil && !dimmed && showsPreview)) {
            let minutes = model.settings.dimAfterMinutes
            guard minutes > 0, live, panel == nil, pen == nil, !dimmed, showsPreview else { return }
            guard (try? await Task.sleep(for: .seconds(minutes * 60))) != nil else { return }
            dimmed = true
        }
    }

    private struct DimKey: Equatable {
        let minutes: Int
        let touch: Int64
        let waits: Bool
    }

    private var stage: some View {
        StageLayout(showsPreview: showsPreview && !previewOff, drawing: previewOff ? nil : pen) { sideways in
            ZStack {
                if previewOff {
                    Text("映りの表示を休んでいます。\n配信は続いています。")
                        .textStyle(.note)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Paint.text2)
                }
                VStack(alignment: .leading, spacing: 8) {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            LiveHeader(nowMs: model.nowMs, panel: $panel)
                            LiveNotices(nowMs: model.nowMs)
                        }
                    }
                    Spacer(minLength: 0)
                    if live {
                        HStack(alignment: .bottom, spacing: 10) {
                            Group {
                                if model.settings.showComments, model.isReadingChat {
                                    CommentOverlayView().frame(maxHeight: sideways ? 170 : 250, alignment: .bottom)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if !model.status.camera.off, let camera = model.activeCamera { ZoomSteps(camera: camera) }
                        }
                    }
                }
                .padding(12)
                if !live { ProgressCover() }
            }
        } controls: { sideways in
            if pen != nil {
                PenControls(
                    pen: Binding(get: { pen ?? DrawingPen() }, set: { pen = $0 }), hasStrokes: model.scenes.active?.drawing?.strokes.isEmpty == false,
                    undo: model.undoStroke, clear: model.clearDrawing, done: { pen = nil }
                )
                .padding(12)
                .frame(width: sideways ? 260 : nil)
            } else {
                controls(sideways)
            }
        }
        .panel(item: $panel) { kind in PanelContent(kind: kind, panel: $panel, startDrawing: { pen = DrawingPen() }) }
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in
            let now = model.nowMs / 10_000
            if now != lastTouch { lastTouch = now }
        })
    }

    @ViewBuilder
    private func controls(_ sideways: Bool) -> some View {
        let muted = model.status.micMuted
        let buttons = Group {
            ToolButton(icon: muted ? .micOff : .mic, label: muted ? "消音中" : "マイク", active: muted, state: muted ? "切" : "入") {
                model.toggleMute()
            }
            ToolButton(icon: .flipCamera, label: "切替", state: "カメラの前後") { model.flipCamera() }
            ToolButton(icon: .scene, label: "場面", state: model.scenes.active?.name) { panel = .scenes }
            if model.isOn(.beauty) { ToolButton(icon: .face, label: "補正") { panel = .effects } }
            ToolButton(icon: .dim, label: "省電力") { dimmed = true }
            ToolButton(icon: .more, label: "ほか") { panel = .more }
        }
        .disabled(!live)
        if sideways {
            // 横持ちでは2列。右手の親指が届く幅に収める。
            ScrollView {
                LazyVGrid(columns: [GridItem(.fixed(74)), GridItem(.fixed(74))]) { buttons }
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center)
            .frame(width: 160)
        } else {
            HStack(spacing: 0) { buttons }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
        }
    }
}

/// 始まるまで・終わるまでの間。
private struct ProgressCover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let starting = model.status.stage == .starting
        VStack(spacing: 18) {
            ProgressView().controlSize(.large).tint(Paint.text)
            Text(
                !starting ? (model.status.delayMs > 0 ? "残りを送って、配信を終えています" : "配信を終えています")
                    : model.status.publish.isReconnecting ? "YouTube につながりません。\nつながるまで試しています" : "配信を始めています"
            )
            .textStyle(.row)
            .multilineTextAlignment(.center)
            if starting {
                SecondaryButton(title: "やめる") { model.cancelStart() }
                    .frame(width: 160)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Paint.slab)
    }
}
