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
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Palette.textMuted)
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
            ToolButton(icon: muted ? "mic.slash.fill" : "mic.fill", label: muted ? "消音中" : "マイク", alert: muted, state: muted ? "切" : "入") {
                model.toggleMute()
            }
            ToolButton(icon: "arrow.triangle.2.circlepath.camera", label: "切替", state: "カメラの前後") { model.flipCamera() }
            ToolButton(icon: "square.on.square", label: "場面", state: model.scenes.active?.name) { panel = .scenes }
            if model.isOn(.beauty) { ToolButton(icon: "wand.and.stars", label: "補正") { panel = .effects } }
            ToolButton(icon: "moon.fill", label: "省電力") { dimmed = true }
            ToolButton(icon: "ellipsis", label: "ほか") { panel = .more }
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

private struct LiveHeader: View {
    let nowMs: Int64
    @Binding var panel: PanelKind?

    @Environment(AppModel.self) private var model

    var body: some View {
        let status = model.status
        HStack(alignment: .top, spacing: 8) {
            FlowLayout(spacing: 6) {
                if let started = status.startedAtMs {
                    let connected = status.publish.isLive
                    Pill(color: connected ? Palette.live : Palette.warning) {
                        Circle().frame(width: 8, height: 8)
                        Text("LIVE")
                        Text(clockText(ms: nowMs - started))
                    }
                    .foregroundStyle(connected ? .white : Palette.onWarning)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(connected ? "配信中" : "つなぎ直しています") \(durationText(ms: nowMs - started))")
                }
                if let viewers = status.viewers {
                    Pill {
                        Image(systemName: "person.2.fill")
                        Text(countText(viewers))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("YouTube で見ている人 \(countText(viewers))人")
                }
                if let likes = status.likes {
                    Pill {
                        Image(systemName: "hand.thumbsup.fill")
                        Text(countText(likes))
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("YouTube の高評価 \(countText(likes))")
                }
                if status.startedAtMs != nil {
                    Button { panel = .status } label: {
                        Pill {
                            Text(speedText(kbps: status.sentKbps))
                            if status.quality.map({ $0.thermalLevel >= .hot }) == true {
                                Image(systemName: "thermometer.high").foregroundStyle(Palette.warning).accessibilityLabel("本体が熱い")
                            }
                            if let percent = model.device.batteryPercent { Text("\(percent)%") }
                        }
                    }
                    .accessibilityHint("配信の状態を見る")
                }
                if status.isRecording {
                    Pill {
                        Image(systemName: "record.circle").foregroundStyle(Palette.live)
                        Text("録画")
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("録画中")
                }
                if let broadcast = status.broadcast {
                    Button { panel = .broadcast } label: {
                        Pill {
                            Image(systemName: "pencil")
                            Text(broadcast.title).lineLimit(1).frame(maxWidth: 150)
                        }
                    }
                    .accessibilityHint("題と公開範囲を変える")
                }
                if status.broadcast == nil, status.publicLive == nil, status.stage == .live, model.canReadPublicChat {
                    Button { panel = .publicChat } label: {
                        Pill {
                            Image(systemName: "text.bubble")
                            Text("コメントを読む")
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            if status.stage == .live {
                Button { panel = .end } label: {
                    Text("終了")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Palette.live)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 48)
                        .background(Palette.text, in: .capsule)
                }
                .buttonStyle(.plain)
                .accessibilityHint("配信を終える")
            }
        }
    }
}

private struct LiveNotices: View {
    let nowMs: Int64

    @Environment(AppModel.self) private var model

    var body: some View {
        let notices = liveNotices(
            status: model.status, device: model.device, chat: model.hasChat ? model.chat.connection : nil, scene: model.scenes.active,
            externalCamera: model.externalCamera
        )
        ForEach(notices, id: \.text) { notice in
            NoticeView(notice: notice, nowMs: nowMs) { action in
                switch action {
                case .end: model.end(completeBroadcast: false)
                case .dismissProblem: model.dismissApiProblem()
                case .dismissLowered: model.dismissStartedLowered()
                case .dismissSetup: model.dismissSetupProblems()
                case .showCamera: model.setCameraOff(false)
                case .skipOpening: model.skipOpening()
                case .openExternalCamera: model.open(.externalCamera)
                case .openScreenShare: model.open(.screenShare)
                case .retryPreview, .useOwnSettings: break
                }
            }
        }
    }
}

/// 始まるまで・終わるまでの間。
private struct ProgressCover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let starting = model.status.stage == .starting
        VStack(spacing: 18) {
            ProgressView().controlSize(.large).tint(Palette.accent)
            Text(
                !starting ? (model.status.delayMs > 0 ? "残りを送って、配信を終えています" : "配信を終えています")
                    : model.status.publish.isReconnecting ? "YouTube につながりません。\nつながるまで試しています" : "配信を始めています"
            )
            .font(.headline)
            .multilineTextAlignment(.center)
            if starting {
                SecondaryButton(title: "やめる") { model.cancelStart() }
                    .background(Palette.surface, in: .rect(cornerRadius: 16))
                    .frame(width: 160)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.scrim)
    }
}

/// お絵描きの道具（F-23）。配信中と、場面の編集で同じものを使う。
struct PenControls: View {
    @Binding var pen: DrawingPen
    let hasStrokes: Bool
    let undo: () -> Void
    let clear: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            FlowLayout(spacing: 4) {
                ForEach(layerColors) { color in
                    Swatch(label: "線の色 \(color.name)", color: Color(argb: color.value), on: pen.color == color.value) { pen.color = color.value }
                }
            }
            Choice(options: [Float(0.006), 0.012, 0.03], selected: pen.width, label: { $0 < 0.01 ? "細い" : $0 < 0.02 ? "ふつう" : "太い" }) { pen.width = $0 }
            HStack(spacing: 8) {
                SecondaryButton(title: "1つ戻す", icon: "arrow.uturn.backward", action: undo)
                SecondaryButton(title: "全部消す", icon: "trash", action: clear)
            }
            .disabled(!hasStrokes)
            PrimaryButton(title: "描き終える", action: done)
        }
    }
}

/// 省電力表示。画面をほぼ消して、熱と電池を抑える。配信は続く。
/// ポケットの中で触れても何も起きないように、長押しだけで戻る。異常があるときだけ、字の色を変える。
struct DimScreen: View {
    let onWake: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var before: CGFloat?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let status = model.status
            let minute = Int(model.nowMs / 60_000)
            VStack(spacing: 14) {
                HStack(spacing: 10) {
                    Circle().fill(status.publish.isLive ? Palette.live : Palette.warning).frame(width: 10, height: 10)
                    if let started = status.startedAtMs {
                        Text(clockText(ms: model.nowMs - started)).font(.system(size: 34, weight: .bold).monospacedDigit())
                    }
                }
                .foregroundStyle(Color(hex: 0xB9C2C9))
                ForEach(dimLines(status), id: \.self) {
                    Text($0).font(.headline).foregroundStyle(Palette.warning).multilineTextAlignment(.center).padding(.horizontal, 32)
                }
                HStack(spacing: 12) {
                    Image(systemName: status.micMuted ? "mic.slash.fill" : "mic.fill")
                        .foregroundStyle(status.micMuted ? Palette.live : Palette.quiet)
                        .accessibilityLabel(status.micMuted ? "マイクは切れています" : "マイクは入っています")
                    if let percent = model.device.batteryPercent { Text("\(percent)%").monospacedDigit() }
                }
                Text("長押しで戻る").font(.subheadline)
            }
            .foregroundStyle(Palette.quiet)
            // 有機 EL の焼き付きを避けるため、1分ごとに場所をずらす。
            .offset(x: CGFloat(minute % 5 * 10 - 20), y: CGFloat(minute % 7 * 14 - 42))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .contentShape(.rect)
        .onLongPressGesture(minimumDuration: 0.6, perform: onWake)
        .accessibilityAction(named: "画面を戻す", onWake)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { darken() }
        .onDisappear { restore() }
        .onChange(of: phase) { if phase == .active { darken() } else { restore() } }
    }

    private var screen: UIScreen? { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first }

    private func darken() {
        guard before == nil, let screen else { return }
        before = screen.brightness
        screen.brightness = 0.01
    }

    private func restore() {
        if let before { screen?.brightness = before }
        before = nil
    }
}
