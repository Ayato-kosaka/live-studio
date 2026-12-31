import LiveApp
import LiveCore
import LiveMedia
import LiveMediaCore
import LiveStream
import SwiftUI

/// 触らないあいだの操作の出し方。`revealing` は、出した直後の、まだ押せないあいだ。
private enum Keys {
    case shown
    case hidden
    case revealing
}

/// 配信中に、この画面の中だけで開く盤面。
private enum Extra: Identifiable {
    case write
    case zoom
    case comment(ChatEvent)

    var id: String {
        switch self {
        case .write: "write"
        case .zoom: "zoom"
        case .comment(let event): event.dedupeKey
        }
    }
}

/// 最後に触った時刻。触るたびに画面を作り直さないように、見張られない入れ物に置く。
@MainActor
private final class LastTouch {
    var at = ProcessInfo.processInfo.systemUptime

    func touch() { at = ProcessInfo.processInfo.systemUptime }

    /// 触らないまま `seconds` たつまで待つ。途中でやめたら false。
    func idle(_ seconds: TimeInterval) async -> Bool {
        touch()
        while true {
            let left = seconds - (ProcessInfo.processInfo.systemUptime - at)
            if left <= 0 { return true }
            guard (try? await Task.sleep(for: .seconds(left))) != nil else { return false }
        }
    }
}

/// 配信中。映像を画面の全部に出し、操作はその上に重ねる。横に引くと、コメントだけ・両方・映像だけが替わる。
/// 替わるのは手元の画面だけで、配信に出る映像には何も伝えない。
struct LiveScreen: View {
    let showsPreview: Bool

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var panel: PanelKind?
    @State private var extra: Extra?
    @State private var dimmed = false
    @State private var pen: DrawingPen?
    @State private var locked = false
    @State private var hint = false
    @State private var muteUndo = false
    @State private var keys = Keys.shown
    @State private var seen = SeenNotices()
    @State private var touch = LastTouch()
    @State private var swipe = ViewSwipe(.both)

    private var live: Bool { model.status.stage == .live }
    private var previewOff: Bool { model.status.quality?.preview == .off }
    private var busy: Bool { panel != nil || extra != nil || pen != nil }

    var body: some View {
        ZStack {
            if dimmed, live {
                DimScreen { dimmed = false }
            } else if let pen {
                drawing(pen)
            } else {
                stage
            }
        }
        .panel(item: $panel) { kind in PanelContent(kind: kind, panel: $panel, startDrawing: { pen = DrawingPen() }, desk: desk) }
        .panel(item: $extra) { extra in
            switch extra {
            case .write: WritePanel { self.extra = nil }
            case .zoom: if let camera = model.activeCamera { ZoomPanel(camera: camera) { self.extra = nil } }
            case .comment(let event): CommentPanel(event: event, reason: model.suspects.first { $0.event.id == event.id }?.reason) { self.extra = nil }
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in touch.touch() }.onEnded { _ in touch.touch() })
        .task(id: Waiting(on: calm && keys == .shown, seconds: Motion.idleRetract)) {
            if !calm { keys = .shown }
            guard calm, keys == .shown, await touch.idle(Motion.idleRetract) else { return }
            keys = .hidden
        }
        .task(id: Waiting(on: live && !busy && !dimmed && showsPreview, seconds: Double(model.settings.dimAfterMinutes) * 60)) {
            let minutes = model.settings.dimAfterMinutes
            guard minutes > 0, live, !busy, !dimmed, showsPreview, await touch.idle(Double(minutes) * 60) else { return }
            dimmed = true
        }
        .task(id: Waiting(on: live && !model.settings.swipeShown, seconds: Self.hintAfter)) {
            guard live, !model.settings.swipeShown, (try? await Task.sleep(for: .seconds(Self.hintAfter))) != nil else { return }
            // 案内より、いま届いた投げ銭や、開いている盤面を先にする。
            while model.live.fresh != nil || busy || locked || dimmed || !showsPreview {
                guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            }
            hint = true
        }
        .onAppear { swipe.start(model.view) }
        .onChange(of: model.view) { if swipe.view != model.view { swipe.settle(model.view) } }
        .onChange(of: reduceMotion, initial: true) { swipe.reduced = reduceMotion }
        .onChange(of: model.live.fresh) {
            guard let fresh = model.live.fresh else { return }
            if hint { closeHint() }
            if let gift = model.gifts.owed.first(where: { $0.id == fresh }) {
                AccessibilityNotification.Announcement([gift.headline, gift.author?.displayName, gift.body].compactMap(\.self).joined(separator: "、")).post()
            }
        }
        .onChange(of: model.device.charging) { seen.battery = nil }
    }

    private struct Waiting: Equatable {
        let on: Bool
        let seconds: Double
    }

    private static let hintAfter = 4.0

    /// 操作を引っこめてよいか。
    private var calm: Bool {
        live && model.status.publish.isLive && !busy && !locked && !hint && !dimmed && !voiceOver && showsPreview && model.view != .comments
    }

    /// 書き込めるのは、自分のチャンネルの配信だけ。
    private var write: (() -> Void)? { model.status.broadcast?.liveChatId == nil ? nil : { extra = .write } }

    private var desk: MoreDesk { MoreDesk(onWrite: write, onDim: { dimmed = true }, onLock: { locked = true }) }

    private func closeHint() {
        hint = false
        model.change { $0.swipeShown = true }
    }

    private func drawing(_ now: DrawingPen) -> some View {
        StageLayout(showsPreview: showsPreview && !previewOff, drawing: now) { _ in } controls: { sideways in
            PenControls(
                pen: Binding(get: { pen ?? now }, set: { pen = $0 }), hasStrokes: model.scenes.active?.drawing?.strokes.isEmpty == false,
                undo: model.undoStroke, clear: model.clearDrawing, done: { pen = nil }
            )
            .padding(12)
            .frame(width: sideways ? 260 : nil)
        }
    }

    private var stage: some View {
        GeometryReader { space in
            let safe = space.safeAreaInsets
            let size = CGSize(width: space.size.width + safe.leading + safe.trailing, height: space.size.height + safe.top + safe.bottom)
            LiveStage(
                frame: LiveFrame(size: size, safe: safe), swipe: swipe, showsPreview: showsPreview && !previewOff, resting: previewOff, locked: $locked, hint: hint, muteUndo: $muteUndo,
                keys: $keys, seen: $seen, panel: $panel, extra: $extra, busy: busy, onWrite: write, onDim: { dimmed = true }, onHintClose: closeHint
            )
            .frame(width: size.width, height: size.height)
            .offset(x: -safe.leading, y: -safe.top)
        }
        // 盤面で字を打つあいだも、映像と操作は動かさない。
        .ignoresSafeArea(.keyboard)
        .background(Paint.ink.ignoresSafeArea())
        .statusBarHidden(live)
        .onVideo()
    }
}

/// 映像と、その上に重ねる物の全部。画面の端から端までを使う。
private struct LiveStage: View {
    let frame: LiveFrame
    let swipe: ViewSwipe
    let showsPreview: Bool
    /// 熱を抑えるために、手元の映りだけを止めている。
    let resting: Bool
    @Binding var locked: Bool
    let hint: Bool
    @Binding var muteUndo: Bool
    @Binding var keys: Keys
    @Binding var seen: SeenNotices
    @Binding var panel: PanelKind?
    @Binding var extra: Extra?
    let busy: Bool
    let onWrite: (() -> Void)?
    let onDim: () -> Void
    let onHintClose: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.leftHanded) private var leftHanded
    @TextScale private var scale

    private var live: Bool { model.status.stage == .live }
    private var large: Bool { scale >= stackedScale }
    private var shown: Bool { keys != .hidden }
    private var undoing: Bool { muteUndo && model.status.micMuted && shown && !locked }
    /// 「コメントだけ」に落ち着いていて、映像は確かめの小さい枠だけか。
    private var small: Bool { live && swipe.view == .comments && swipe.settled }
    /// 投げ銭の一覧は右の端まで札を並べ、字が大きいときは一覧に幅が要るので、確かめの映像は出さない。
    private var monitor: Bool { frame.sideways || (!large && model.live.filter != .money) }

    var body: some View {
        let status = model.status
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Paint.ink
                if live, swipe.view == .comments || !swipe.settled { face(status) }
                video(status)
                if live, !small { column(status) }
            }
            .gesture(SidePan(enabled: live && !busy && !locked, onMove: { swipe.drag($0 / frame.size.width) }, onEnd: { travel, speed in
                guard let next = swipe.release(travel, width: frame.size.width, speed: speed) else { return }
                if hint { onHintClose() }
                model.show(next)
            }))
            if resting, !small {
                Text("映りの表示を休んでいます。\n配信は続いています。")
                    .textStyle(.note)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Paint.text2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            if live { top(status) }
            if live, small, frame.sideways { besideList(status) }
            if live, !locked { controls(status) }
            if live, locked { LockCover(frame: frame) { locked = false } }
            if live, hint { SwipeHint(swipe: swipe, frame: frame, onClose: onHintClose) }
            if !live { LiveProgress(frame: frame) }
        }
        .animation(reduceMotion ? Motion.reduced : shown ? Motion.restore : Motion.retract, value: shown)
    }

    // MARK: 映像

    private func video(_ status: LiveStatus) -> some View {
        let out = max(swipe.place, 0) * frame.size.width
        let portrait = model.settings.orientation == .portrait
        let whole = frame.video(portrait: portrait, fill: model.settings.fillPreview)
        let ratio: CGFloat = portrait ? 9 / 16 : 16 / 9
        let slot = small ? CGRect(origin: frame.monitorOrigin, size: frame.monitor) : CGRect(x: out, y: 0, width: frame.size.width, height: frame.size.height)
        let width = min(frame.monitor.width, frame.monitor.height * ratio)
        let picture = small ? CGRect(x: (frame.monitor.width - width) / 2, y: (frame.monitor.height - width / ratio) / 2, width: width, height: width / ratio) : whole
        return ZStack(alignment: .topLeading) {
            Color.black
            if showsPreview {
                EnginePreview(engine: model.services.parts.engine)
                    .overlay { if live, !small, !locked { VideoTouch() } }
                    .overlay { if live, !small, !locked { InsetOver() } }
                    .frame(width: max(picture.width, 1), height: max(picture.height, 1))
                    .offset(x: picture.minX, y: picture.minY)
            }
            if status.camera.off { Paint.ink }
            // 動いている面と、奥のコメントとの境い目。
            if !small, !swipe.settled { Paint.ink.frame(width: 3) }
        }
        .frame(width: slot.width, height: slot.height, alignment: .topLeading)
        .clipped()
        .overlay {
            if small {
                Button { model.show(.both) } label: { Rectangle().strokeBorder(Paint.white, lineWidth: 2).contentShape(.rect) }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("いまの映像")
                    .accessibilityHint("映像を大きくする")
                    .accessibilityIdentifier("monitor")
            }
        }
        .opacity(small ? (monitor ? 1 : 0) : swipe.alpha)
        .allowsHitTesting(!small || monitor)
        .accessibilityHidden(small && !monitor)
        .offset(x: slot.minX, y: slot.minY)
    }

    /// 前のカメラの小窓が、手元の画面のどこに来るか。コメントを重ねない。
    private func inset(_ status: LiveStatus) -> CGRect? {
        guard !status.camera.off, model.capabilities.frontAndBackTogether, let pip = model.scenes.active?.pip, pip.visible else { return nil }
        let whole = frame.video(portrait: model.settings.orientation == .portrait, fill: model.settings.fillPreview)
        let part = pip.frame
        return CGRect(
            x: whole.minX + whole.width * CGFloat(part.x), y: whole.minY + whole.height * CGFloat(part.y),
            width: whole.width * CGFloat(part.width), height: whole.height * CGFloat(part.height)
        )
    }

    // MARK: 映像の上に積む物

    private func notices(roomy: Bool, covered: Bool) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            LiveNotices(nowMs: model.nowMs, roomy: roomy && !large && !frame.sideways, cameraCovered: covered, seen: $seen, onDim: onDim)
        }
    }

    private func column(_ status: LiveStatus) -> some View {
        let gifts = model.gifts
        let desk = model.live
        let card = gifts.latest.flatMap { shown || desk.fresh == $0.id ? $0 : nil }
        // 映像だけの表示でも、投げ銭と知らせは出す。
        let talking = model.isReadingChat && (swipe.view != .video || !swipe.settled)
        let most = card != nil || (frame.sideways && desk.undoable != nil) ? 1 : large || frame.sideways ? 2 : 3
        let recent = talking ? Array(model.comments.lazy.filter { !$0.owesThanks }.suffix(most).reversed()) : []
        let pip = inset(status)
        let low = pip.map { $0.midY > frame.size.height / 2 } ?? false
        let top = max(frame.lens + Space.touch + 8, pip.map { low || frame.sideways ? 0 : $0.maxY + 8 } ?? 0)
        let bottom = frame.keys + LiveFrame.gap + (locked ? LockCover.height : shown ? LiveFrame.keyHeight : 0)
        let widest = min(frame.width * 0.78, 330)
        // 小窓が下にあるときは、空いているほうへよける。
        let free: (CGFloat, CGFloat) = if low, let pip {
            pip.minX < frame.size.width - pip.maxX ? (pip.maxX + 8, frame.size.width - pip.maxX - 16) : (0, pip.minX - 8)
        } else { (0, widest) }
        let start = max(free.0, frame.indent)
        let undo = undoing && !frame.sideways ? CGSize(width: leftHanded ? frame.width : MuteUndo.width + LiveFrame.gap, height: 64) : .zero
        let away = min(swipe.place, 0) * frame.size.width
        return VideoStack(undo: undo, bubbleStart: start, bubbleWidth: max(min(widest, free.1), 150)) {
            if status.camera.off {
                CameraOffCover(roomy: !large && frame.size.height >= 800, sideways: frame.sideways) { model.setCameraOff(false) }.layoutValue(key: Place.self, value: .cover)
            }
            if status.micMuted, !undoing {
                MutedBar(roomy: !large && !frame.sideways) { model.toggleMute() }.padding(.leading, frame.indent).layoutValue(key: Place.self, value: .above)
            }
            ForEach(recent, id: \.dedupeKey) { event in
                CommentBubble(event: event, lines: event.dedupeKey == recent.first?.dedupeKey ? 4 : 2) { extra = .comment(event) }
                    .opacity(swipe.alpha)
                    .offset(x: away)
                    .layoutValue(key: Place.self, value: .bubble)
            }
            if talking { PinnedTag().padding(.trailing, 60).offset(x: away) }
            if !model.isReadingChat, status.broadcast == nil, status.publicLive == nil, model.canReadPublicChat {
                Button { panel = .publicChat } label: {
                    SlabTag { Text("コメントを読む").textStyle(.row).padding(.vertical, 8) }
                }
                .buttonStyle(PressStyle())
                .padding(.leading, frame.indent)
            }
            if frame.sideways, let card {
                // 横向きは高さが無い。積むと左上の板に重なるので、右へ並べる。
                HStack(alignment: .bottom, spacing: 8) {
                    tag(card).frame(width: 340)
                    VStack(alignment: .leading, spacing: 8) { asides(gifts, card) }.frame(maxWidth: 280, alignment: .leading)
                }
            } else {
                asides(gifts, card)
                if let card { tag(card).padding(.trailing, 12) }
            }
            notices(roomy: true, covered: true).frame(maxWidth: frame.sideways ? 420 : .infinity, alignment: .leading)
            if (talking && !model.comments.isEmpty) || card != nil {
                LogoOnVideo().padding(.leading, frame.indent).offset(x: card == nil ? away : 0)
            }
        }
        .animation(reduceMotion ? Motion.reduced : Motion.giftIn, value: card?.id)
        .padding(.leading, frame.safe.leading)
        .padding(.trailing, frame.safe.trailing + frame.column)
        .padding(.top, top)
        .padding(.bottom, bottom)
        .offset(x: max(swipe.place, 0) * frame.size.width)
    }

    private func tag(_ card: ChatEvent) -> some View {
        GiftTag(gift: card, unfolded: model.live.unfolded == card.id && !frame.sideways, onDark: model.status.camera.off, onThanks: { model.thank(card) }, onOpen: { extra = .comment(card) })
            .transition(reduceMotion ? .opacity : .move(edge: .leading))
    }

    @ViewBuilder
    private func asides(_ gifts: Gifts, _ card: ChatEvent?) -> some View {
        if shown, gifts.owed.count > (card == nil ? 0 : 1) { OwedTag(count: gifts.owed.count) { model.showOwed() } }
        if shown, let gift = model.live.undoable { ThankedTag(gift: gift) { model.undoThanks(gift) }.padding(.trailing, frame.sideways ? 0 : 12) }
    }

    // MARK: コメントだけ

    private func face(_ status: LiveStatus) -> some View {
        CommentsFace(
            gifts: model.gifts, keepClear: frame.sideways || !monitor ? 0 : frame.monitor.width + Space.edge + 10, logo: !frame.sideways,
            onOpen: { extra = .comment($0) }, onWrite: { onWrite?() }, onPublicChat: { panel = .publicChat }
        ) {
            if status.micMuted, !undoing { MutedBar(roomy: false) { model.toggleMute() }.padding(.vertical, 4) }
            notices(roomy: false, covered: false)
        }
        .overlay(alignment: .leading) { if frame.sideways { Paint.groove.frame(width: Space.hairline) } }
        .padding(.leading, frame.safe.leading + (frame.sideways ? 292 : 0))
        .padding(.trailing, frame.safe.trailing + frame.column)
        .padding(.top, frame.sideways ? 6 : frame.lens + Space.touch + 6)
        .padding(.bottom, frame.sideways ? frame.keys : frame.keys + LiveFrame.keyHeight + 4)
        .opacity(swipe.alpha)
    }

    /// 横向きの「コメントだけ」で、確かめの映像の下に置く、人数とロゴ。
    private func besideList(_ status: LiveStatus) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            people(status)
            if !model.comments.isEmpty { Link(destination: OfficialPages.youtube) { SlimLogo() }.accessibilityLabel("developed with YouTube（YouTube を開く）") }
        }
        .offset(x: frame.safe.leading + 16, y: frame.monitorOrigin.y + frame.monitor.height + 6)
    }

    // MARK: 端の板

    private func people(_ status: LiveStatus) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            People(status: status, epochMs: model.services.parts.clock.epochMs(), frame: frame) { panel = .status }
        }
    }

    @ViewBuilder
    private func top(_ status: LiveStatus) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in Tally(status: status, nowMs: model.nowMs, frame: frame) }
            .padding(.leading, frame.safe.leading + frame.indent)
        if !(small && frame.sideways) {
            people(status).padding(.trailing, frame.safe.trailing).frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func controls(_ status: LiveStatus) -> some View {
        let left = leftHanded && !frame.sideways
        if shown {
            LensBar(
                camera: status.camera.off ? nil : model.activeCamera, zoom: status.camera.zoom, settingsOpen: panel == .camera,
                onSettings: { panel = panel == .camera ? nil : .camera }, onZoom: { model.setZoom($0) }, onFineZoom: { extra = .zoom }, onFlip: { model.flipCamera() }
            )
            .modifier(Slide(to: .leading, at: .topLeading, padding: EdgeInsets(top: frame.lens, leading: frame.safe.leading, bottom: 0, trailing: 0)))
            EndKey(onAsk: { panel = .end }, onShort: { model.say("押し続けて、終了へ") })
                .modifier(Slide(to: .trailing, at: .topTrailing, padding: EdgeInsets(top: frame.lens, leading: 0, bottom: 0, trailing: frame.safe.trailing)))
            ViewKeys(view: model.view, narrow: frame.narrow) { model.show($0) }
                .modifier(Slide(to: .bottom, at: left ? .bottomTrailing : .bottomLeading, padding: EdgeInsets(top: 0, leading: frame.safe.leading + frame.indent, bottom: frame.keys, trailing: frame.safe.trailing)))
            LiveKeys(
                muted: status.micMuted, frame: frame,
                onMute: {
                    // 通話中は、消音を外しても声は入らない。戻すのは、自分で切ったときだけ。
                    muteUndo = !status.micMuted
                    model.toggleMute()
                },
                onFace: model.isOn(.beauty) ? { panel = .effects } : nil, onWrite: onWrite, onMore: { panel = .more }
            )
            .modifier(Slide(to: frame.sideways ? .trailing : .bottom, at: left ? .bottomLeading : .bottomTrailing, padding: EdgeInsets(top: 0, leading: frame.safe.leading, bottom: frame.keys, trailing: frame.safe.trailing)))
        }
        if undoing {
            MuteUndo(timed: !voiceOver) {
                muteUndo = false
                if model.status.micMuted { model.toggleMute() }
            } onGone: {
                muteUndo = false
            }
            .modifier(Slide(to: left ? .leading : .trailing, at: left ? .bottomLeading : .bottomTrailing, padding: EdgeInsets(
                top: 0, leading: frame.safe.leading, bottom: frame.sideways ? frame.keys : frame.keys + LiveFrame.keyHeight + LiveFrame.gap, trailing: frame.safe.trailing + frame.column
            )))
        }
        if swipe.held { ViewDial(place: swipe.place).padding(.bottom, frame.keys + LiveFrame.keyHeight + 8).frame(maxHeight: .infinity, alignment: .bottom) }
        if keys != .shown {
            RevealCover {
                guard keys == .hidden else { return }
                keys = .revealing
                Task {
                    // 出すために触った指で、出てきたボタンまで押さない。
                    try? await Task.sleep(for: .milliseconds(250))
                    if keys == .revealing { keys = .shown }
                }
            }
        }
        if keys == .hidden, !model.gifts.owed.isEmpty {
            OwedMark(count: model.gifts.owed.count) { model.showOwed() }
                .padding(.top, frame.lens)
                .padding(.trailing, frame.safe.trailing)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }
}

/// 触らないあいだ、板を近い端へ引っこめる。
private struct Slide: ViewModifier {
    let to: Edge
    let at: Alignment
    let padding: EdgeInsets

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.padding(padding).transition(reduceMotion ? .opacity : .move(edge: to)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: at)
    }
}

/// 映像の上の指。1回触るだけでは何も替えない。押し続けるとピントを固定し、もう一度触ると外す。
private struct VideoTouch: View {
    @Environment(AppModel.self) private var model
    @State private var zoomAtStart: Float?

    var body: some View {
        GeometryReader { space in
            let size = space.size
            ZStack {
                Color.clear.contentShape(.rect)
                // 固定しているあいだ、どこに合わせたかを出しておく。
                if let focus = model.status.camera.focus {
                    Color.clear
                        .frame(width: 64, height: 64)
                        .markFrame()
                        .position(x: CGFloat(focus.x) * size.width, y: CGFloat(focus.y) * size.height)
                        .allowsHitTesting(false)
                }
            }
            .gesture(HoldAt { at in
                guard model.activeCamera?.hasFocusPoint == true, size.width > 0, size.height > 0 else { return }
                let point = FocusPoint(x: Float(at.x / size.width), y: Float(at.y / size.height))
                model.adjustCamera { $0.focus = point }
            })
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        let start = zoomAtStart ?? model.status.camera.zoom
                        zoomAtStart = start
                        model.setZoom(start * Float(value.magnification))
                    }
                    .onEnded { _ in zoomAtStart = nil }
            )
            .gesture(model.settings.doubleTapFlips ? TapGesture(count: 2).onEnded { model.flipCamera() } : nil)
            .onTapGesture { if model.status.camera.focus != nil { model.adjustCamera { $0.focus = nil } } }
        }
        .accessibilityElement()
        .accessibilityLabel("配信に映っている絵")
    }
}

/// コメントに添える公式のロゴ。映像を広く見せるため、字の高さは変えずに、板だけを細くする。
private struct SlimLogo: View {
    var body: some View {
        Image("DevelopedWithYouTube").resizable().scaledToFit().frame(width: 199, height: 42).frame(width: 199, height: 26).clipped().background(Paint.slab).contentShape(.rect)
    }
}

/// 歩きながら触れてもほかのアプリへ移らないように、押すと一覧を開くだけにする。
private struct LogoOnVideo: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.show(.comments) } label: { SlimLogo() }
            .buttonStyle(PressStyle())
            .accessibilityLabel("developed with YouTube（コメントを開く）")
    }
}

/// `VideoStack` の中での役目。
private enum Place: LayoutValueKey {
    enum Role {
        /// 残った場所の中央に置く。
        case cover
        /// いつもコメントの上に出す。
        case above
        /// コメント。新しい順に渡す。
        case bubble
        /// 下に積む札と知らせ。上から順に渡す。
        case rest
    }

    static let defaultValue = Role.rest
}

/// 映像の上に、下から順に積む。入らなくなったら、古いコメント・上の札の順に休ませる。左上の板に重ねると、どちらも押せない。
private struct VideoStack: Layout {
    /// 右下に「戻す」が出ているあいだの大きさ。隣に収まるコメントは幅だけをせばめ、収まらない札は列ごと上へ逃がす。
    let undo: CGSize
    let bubbleStart: CGFloat
    let bubbleWidth: CGFloat

    private static let gap: CGFloat = 8
    private static let tight: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let wide = ProposedViewSize(width: bounds.width, height: nil)
        func measured(_ role: Place.Role) -> [(view: LayoutSubview, size: CGSize)] {
            subviews.filter { $0[Place.self] == role }.map { ($0, $0.sizeThatFits(wide)) }
        }
        /// 入らない物は、消す代わりに画面の外へ置く。
        func rest(_ view: LayoutSubview) { view.place(at: CGPoint(x: bounds.minX, y: bounds.maxY + 4_000), proposal: wide) }

        let (covers, heads) = (measured(.cover), measured(.above))
        var room = bounds.height - (covers + heads).reduce(0) { $0 + $1.size.height + Self.gap }
        var kept: [(view: LayoutSubview, size: CGSize)] = []
        var full = false
        for item in measured(.rest).reversed() where item.size.height > 0 {
            room -= item.size.height + Self.gap
            if room < -Self.gap { full = true }
            if full { rest(item.view) } else { kept.append(item) }
        }
        let beside = bounds.width - undo.width
        let lift = kept.contains { $0.size.width > beside } ? undo.height : 0
        var y = bounds.maxY - lift
        for (view, size) in kept {
            y -= size.height
            view.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(size))
            y -= Self.gap
        }
        var free = y - bounds.minY - (covers + heads).reduce(0) { $0 + $1.size.height + Self.gap }
        var over = false
        for (index, view) in subviews.filter({ $0[Place.self] == .bubble }).enumerated() {
            let most = index == 0 && lift == 0 ? min(bubbleWidth, beside - bubbleStart) : bubbleWidth
            let size = view.sizeThatFits(ProposedViewSize(width: most, height: nil))
            if free < size.height { over = true }
            guard !over else {
                rest(view)
                continue
            }
            free -= size.height + Self.tight
            y -= size.height
            view.place(at: CGPoint(x: bounds.minX + bubbleStart, y: y), proposal: ProposedViewSize(size))
            y -= Self.tight
        }
        for (view, size) in heads {
            y -= size.height + Self.tight
            view.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(size))
        }
        for (view, size) in covers {
            view.place(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.minY + max((y - bounds.minY - size.height) / 2, 0)), proposal: ProposedViewSize(size))
        }
    }
}
