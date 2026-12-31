import LiveApp
import LiveCore
import LiveMediaCore
import SwiftUI

/// 配信前の準備。映りを見ながら、足りないものだけを埋めて始める。
struct PrepareScreen: View {
    let showsPreview: Bool

    @Environment(AppModel.self) private var model
    @State private var panel: PanelKind?

    var body: some View {
        TimelineView(.everyMinute) { time in
            GeometryReader { space in
                let place = TopPlace(space.safeAreaInsets)
                StageLayout(showsPreview: showsPreview) { sideways in
                    ZStack(alignment: .top) {
                        if opening { OpeningSky(hour: hourOf(time.date), top: space.safeAreaInsets.top) }
                        PrepareTop(place: place, opening: opening, sideways: sideways, panel: $panel)
                    }
                } controls: { sideways in
                    let full = space.size.height + space.safeAreaInsets.top + space.safeAreaInsets.bottom
                    PrepareBoard(
                        sideways: sideways, width: min(space.size.width * 0.46, 340),
                        // 字を大きくしていても、左上の操作と小窓は隠さない。
                        tallest: space.size.height - max(place.bar + CameraBar.height + 8, full * 0.3 - space.safeAreaInsets.top)
                    ) {
                        SkyBand(hour: hourOf(time.date))
                    } content: {
                        notices
                        DestinationSummary { panel = .destination }
                        TimeRow(date: time.date)
                        PrepareTools(panel: $panel)
                        if model.canStart, model.destination == .account {
                            UploadNotice(button: "引いて始める", act: "で配信を始めると")
                                // 始めるレバーと一緒に見えるところで止める。
                                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                                .padding(.horizontal, Space.edge)
                                .padding(.top, 10)
                        }
                    } start: {
                        if model.canStart {
                            StartLever { if !model.start() { panel = .destination } }
                        } else {
                            PrimaryButton(title: "配信先を決める") { panel = .destination }.accessibilityIdentifier("start")
                        }
                    }
                }
            }
            // 盤面で字を打つあいだも、大きさを変えない。
            .ignoresSafeArea(.keyboard)
        }
        // 端末の帯があると、左上と右上の表示に時計と電池が重なる。
        .statusBarHidden()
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

    private var opening: Bool { model.status.engine == .idle || model.status.engine == .preparing }

    @ViewBuilder private var notices: some View {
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
        if let notice = insetNotice(model.status) { NoticeView(notice: notice, nowMs: model.nowMs) { _ in } }
    }
}

/// 上の角の表示と、その下の操作の場所。切り欠きの両わきに表示を入れ、切り欠きの無い端末でも同じ高さから始める。
private struct TopPlace {
    static let tag: CGFloat = 46

    /// 表示を、安全な範囲の外（切り欠きのわき）まで上げる高さ。
    let lift: CGFloat
    /// 安全な範囲の上の端から、操作までの間。
    let bar: CGFloat
    /// 画面の角の丸みに字が掛からない、端からの幅。
    let edge: CGFloat

    init(_ safe: EdgeInsets) {
        lift = safe.top
        bar = max(Self.tag + 12 - safe.top, 0)
        edge = safe.top > 20 ? 24 : Space.edge
    }
}

/// カメラが開くまでの絵。下の帯と同じ時刻から選ぶので、夜の帯の上に朝の空が出ることは無い。
private struct OpeningSky: View {
    /// 絵の縦横の比と、絵の中でスマートフォンが終わる高さ。
    private static let ratio: CGFloat = 1.78
    private static let phoneBottom: CGFloat = 0.56

    let hour: Double
    let top: CGFloat

    var body: some View {
        GeometryReader { space in
            // 人の頭と、手に持つスマートフォンが、上の操作と下の盤面のあいだに入る大きさと場所。
            let full = space.size.width, height = space.size.height
            let width = max(full, min(full * 1.24, height * 0.96 / (Self.ratio * Self.phoneBottom)))
            let picture = width * Self.ratio
            ArtImage(skyArt(hour), mode: .fill)
                .frame(width: width, height: picture)
                .offset(x: max(full - width, full * -0.09), y: min(max(height * 0.96 - picture * Self.phoneBottom, min(height - picture, 0)), 0))
                .frame(width: full, height: height, alignment: .topLeading)
                .clipped()
        }
        .padding(.top, -top)
        .ignoresSafeArea(edges: .horizontal)
        .allowsHitTesting(false)
    }
}

/// 映像の上の操作。左上にカメラ、右上に端末の状態とアプリの設定。
private struct PrepareTop: View {
    let place: TopPlace
    let opening: Bool
    let sideways: Bool
    @Binding var panel: PanelKind?

    @Environment(AppModel.self) private var model

    var body: some View {
        // 横に持って縦の映像を撮るときは、映像が細い。上に並べると小窓に重なるので、下に置く。
        let low = sideways && model.settings.orientation == .portrait && !model.settings.fillPreview
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                CornerTag(corner: .bottomTrailing, edge: place.edge) {
                    Text(opening ? "カメラを開いています" : "準備中").textStyle(.key)
                    if !opening { MicLevel(level: model.status.micMuted ? nil : model.status.micPeak) }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                DeviceTag(device: model.device, edge: place.edge)
            }
            .padding(.top, -place.lift)
            HStack(spacing: 0) {
                if !low { bar }
                Spacer(minLength: 0)
                SlabIcon(icon: .gear, label: "アプリの設定", badge: model.hasNews, corner: .bottomLeading) { model.open(.settings) }
                SlabIcon(icon: .more, label: "ほか", corner: .bottomLeading) { panel = .more }
            }
            .padding(.top, place.lift + place.bar - TopPlace.tag)
            Spacer(minLength: 0)
            if low { bar.padding(.bottom, 12) }
        }
    }

    private var bar: some View { CameraBar(onSettings: { panel = .camera }, onZoomDial: { panel = .zoom }) }
}

/// 切り欠きのわきの表示。
private struct CornerTag<Content: View>: View {
    let corner: CutShape.Corner
    let edge: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        let left = corner == .bottomTrailing
        VStack(alignment: left ? .leading : .trailing, spacing: 1) { content }
            .foregroundStyle(Paint.white)
            .padding(left ? .leading : .trailing, edge)
            .padding(left ? .trailing : .leading, 14)
            .padding(.bottom, 5)
            .frame(height: TopPlace.tag, alignment: .bottom)
            .background(Paint.slab, in: CutShape(corner: corner))
    }
}

/// 声が入っているか。切っていれば、切の絵だけを出す。
private struct MicLevel: View {
    let level: Float?

    var body: some View {
        HStack(spacing: 4) {
            LineIcon(level == nil ? .micOff : .mic, size: 15)
            if let level {
                // 小さい声でも動きが見えるように、下のほうを広げる。
                Paint.groove.frame(width: 26, height: 5).overlay(alignment: .leading) { Paint.white.frame(width: 26 * CGFloat(min(level, 1).squareRoot())) }
            }
        }
        .frame(height: 16)
        .accessibilityLabel(level == nil ? "マイクは切れています" : "マイクは入っています")
    }
}

/// 回線と電池。測れないものは出さない。
private struct DeviceTag: View {
    let device: DeviceState
    let edge: CGFloat

    var body: some View {
        if !device.online || device.batteryPercent != nil {
            CornerTag(corner: .bottomLeading, edge: edge) {
                HStack(spacing: 4) {
                    if !device.online { LineIcon(.signalOff, size: 15).foregroundStyle(Paint.danger) }
                    Text(device.online ? "電池" : "圏外").textStyle(.key)
                }
                .frame(height: 15)
                if let percent = device.batteryPercent {
                    HStack(spacing: 3) {
                        LineIcon(device.charging == true ? .batteryCharging : .battery, size: 14)
                        Text("\(percent)%").font(TextKind.number.font(scale: 0.95))
                    }
                    .foregroundStyle(percent < 20 && device.charging != true ? Paint.danger : .white)
                    .frame(height: 18)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(device.spoken)
        }
    }
}

/// 下の盤面。字を大きくしていても、始めるレバーは隠さず、あいだの中身のほうを送る。
private struct PrepareBoard<Sky: View, Content: View, Start: View>: View {
    let sideways: Bool
    let width: CGFloat
    let tallest: CGFloat
    @ViewBuilder let sky: Sky
    @ViewBuilder let content: Content
    @ViewBuilder let start: Start

    @State private var inside: CGFloat = 0
    @State private var fixed: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            sky
            ScrollView {
                VStack(spacing: 0) { content }.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { inside = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollCue()
            .frame(height: sideways ? nil : max(min(inside, tallest - fixed), 0))
            VStack(spacing: 0) { start }
                .padding(.horizontal, Space.edge)
                .padding(.top, 12)
                .padding(.bottom, Space.gesture)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fixed = $0 + 32 }
        }
        .frame(width: sideways ? width : nil)
        .background { Paint.panel.ignoresSafeArea(edges: sideways ? [.trailing, .vertical] : [.bottom, .horizontal]) }
        .onPanel()
    }
}

/// どこへ・どの名前で配信するか。
private struct DestinationSummary: View {
    let action: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        let (title, detail) = summary
        let picture = "\(orientationText(model.settings.orientation)) \(resolutionText(model.settings.quality.resolution))"
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).textStyle(.title).lineLimit(2).minimumScaleFactor(0.8)
                    Words("\(detail)・\(picture)", .note).foregroundStyle(Paint.text2).lineLimit(3)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                LineIcon(.edit)
            }
            .padding(.leading, Space.edge)
            .padding(.trailing, 18)
            .padding(.top, 13)
            .padding(.bottom, 4)
            .frame(minHeight: Space.touch)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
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
        case .account: return (settings.title, [privacyText(settings.privacy), model.account.channel?.title].compactMap(\.self).joined(separator: "・"))
        }
    }
}

/// いまの時刻と、配信の向き。
private struct TimeRow: View {
    let date: Date

    @Environment(AppModel.self) private var model
    @TextScale private var scale

    var body: some View {
        let layout = scale > 1.4 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(timeText(epochMs: Int64(date.timeIntervalSince1970 * 1_000))).font(TextKind.value.font(scale: min(scale, 1.1) * 0.86))
                Words(Self.day.string(from: date), .note).foregroundStyle(Paint.text2)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            orientation
        }
        .padding(.leading, Space.edge)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var orientation: some View {
        let portrait = model.settings.orientation == .portrait
        return Button { model.setOrientation(portrait ? .landscape : .portrait) } label: {
            HStack(spacing: 6) {
                LineIcon(portrait ? .portrait : .landscape, size: 22)
                Text(portrait ? "縦で配信" : "横で配信").textStyle(.label)
            }
            .padding(.leading, scale > 1.4 ? 0 : Space.edge)
            .padding(.trailing, Space.edge)
            .frame(minHeight: Space.touch)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(portrait ? "縦" : "横")
        .accessibilityValue("配信の向き")
        .accessibilityHint(portrait ? "横にする" : "縦にする")
    }

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()
}

private struct PrepareTools: View {
    @Binding var panel: PanelKind?

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            if model.isOn(.beauty) {
                let on = !model.settings.effects.isNeutral
                BoardTool(icon: .face, label: "顔と色", state: on ? "入" : "切", active: on) { panel = .effects }
                seam
            }
            BoardTool(icon: .parts, label: "足す") {
                if let scene = model.scenes.active { model.edit(scene) }
            }
            seam
            BoardTool(icon: .scene, label: "場面", state: model.scenes.active?.name) { panel = .scenes }
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .top) { Paint.groove.frame(height: Space.hairline) }
        .groove()
    }

    private var seam: some View { Paint.groove.frame(width: Space.hairline) }
}

private struct BoardTool: View {
    let icon: AppIcon
    let label: String
    var state: String?
    var active = false
    let action: () -> Void

    @TextScale private var scale

    var body: some View {
        // 字を大きくしていると、絵と字は横に並ばない。
        let layout = scale > 1.2 ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
        Button(action: action) {
            layout {
                LineIcon(icon)
                Text(label).textStyle(.button).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(4)
            .frame(maxWidth: .infinity, minHeight: 60, maxHeight: .infinity)
            .overlay(alignment: .top) { if active { SelectedMark() } }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(state ?? "")
        .accessibilityAddTraits(.isButton)
    }
}
