import LiveApp
import LiveCore
import SwiftUI

extension ChatEvent {
    /// 1行で言うとき。
    var shortText: String { body.allSatisfy(\.isWhitespace) ? headline ?? "" : body }

    fileprivate var hasBody: Bool { !body.allSatisfy(\.isWhitespace) }
}

/// 映像の上に出す、1件のコメント。押すと、その人への操作を出す。
struct CommentBubble: View {
    let event: ChatEvent
    let lines: Int
    let onOpen: () -> Void

    @Environment(AppModel.self) private var model
    @TextScale private var scale

    var body: some View {
        // 字を大きくしているときは、名前の残りに本文の1、2字だけが入って読みにくい。
        let stacked = scale >= stackedScale
        Button(action: onOpen) {
            words(stacked)
                .textRenderer(RoleFrames())
                .foregroundStyle(Paint.text)
                .lineLimit(stacked ? lines + 1 : lines)
                .multilineTextAlignment(.leading)
                .padding(.leading, Space.edge)
                .padding(.trailing, 13)
                .padding(.top, 4)
                .padding(.bottom, 5)
                .background(Paint.slab, in: CutShape(cut: Space.cutComment))
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .disabled(event.author == nil)
        .accessibilityLabel([event.author?.displayName, event.author?.role, event.headline, event.hasBody ? event.body : nil].compactMap(\.self).joined(separator: "、"))
        .accessibilityHint("操作を開く")
        .accessibilityIdentifier("bubble")
    }

    private func words(_ stacked: Bool) -> Text {
        let size = TextKind.commentOnVideo.spec.size * min(scale, TextKind.commentOnVideo.spec.most) * CGFloat(model.settings.commentScale)
        var text = Text("")
        if let author = event.author {
            // 映像の上では、名前より本文を読めるようにする。
            let name = author.displayName
            let small = Font.custom(TextFont.bold, fixedSize: size * 0.79)
            text = Text(name.count <= 12 ? name : name.prefix(11) + "…").font(small).foregroundColor(StudioTokens.white2)
            if let role = author.role {
                text = text + Text(" ").font(small) + Text("\u{A0}\(role)\u{A0}").font(.custom(TextFont.bold, fixedSize: size * 0.7)).customAttribute(RoleMark())
            }
            text = text + Text(stacked ? "\n" : " ")
        }
        return text + Text([event.headline, event.hasBody ? event.body : nil].compactMap(\.self).joined(separator: "　")).font(.custom(TextFont.bold, fixedSize: size))
    }
}

private struct RoleMark: TextAttribute {}

/// 文の中の役目の字だけを、枠で囲む。
private struct RoleFrames: TextRenderer {
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                if run[RoleMark.self] != nil {
                    context.stroke(Path(run.typographicBounds.rect.insetBy(dx: 0.6, dy: 1.5)), with: .color(StudioTokens.white), lineWidth: 1.2)
                }
                context.draw(run)
            }
        }
    }
}

/// 配信に固定しているコメント。押すと外す。
struct PinnedTag: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let pinned = model.pinned {
            Button { model.unpin() } label: {
                HStack(spacing: 10) {
                    LineIcon(.pin, size: 18)
                    Text(pinned.shortText).textStyle(.note).lineLimit(1)
                    LineIcon(.close, size: 18)
                }
                .foregroundStyle(Paint.buttonText)
                .padding(.leading, Space.edge)
                .padding(.trailing, 12)
                .frame(minHeight: Space.touch)
                .background(Paint.button, in: CutShape(cut: Space.cutComment))
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("固定中: \(pinned.shortText)")
            .accessibilityHint("固定を外す")
        }
    }
}

/// 「コメントだけ」の表示。映像の代わりに画面の全部を使い、確かめの小さい映像は、呼ぶ側が上に重ねる。
struct CommentsFace<Notices: View>: View {
    let gifts: Gifts
    /// 右に空けておく幅。確かめの映像が来る。
    let keepClear: CGFloat
    /// 横向きでは、ロゴを左の列に置くので、ここには出さない。
    let logo: Bool
    let onOpen: (ChatEvent) -> Void
    let onWrite: () -> Void
    let onPublicChat: () -> Void
    @ViewBuilder let notices: Notices

    @Environment(AppModel.self) private var model

    private var canManage: Bool { model.status.broadcast?.liveChatId != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.isReadingChat {
                filters
                PinnedTag()
                Group {
                    if model.live.filter == .money { GiftList(gifts: gifts, onOpen: onOpen) } else { CommentList(gifts: gifts, keepClear: keepClear, onOpen: onOpen) }
                }
                .frame(maxHeight: .infinity)
                notices
                // 審査の決まりで、コメントを出す所には必ず置く。
                if logo, !model.comments.isEmpty { Link(destination: OfficialPages.youtube) { YouTubeLogo() }.accessibilityLabel("developed with YouTube（YouTube を開く）") }
                // URL から読んでいるだけの配信には、書き込めない。
                if canManage { writeField }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    EmptyState(title: "コメントは、ここに出ます", note: "コメントを読める配信につなぐと、映像の代わりに大きい字で並びます。")
                    if model.status.broadcast == nil, model.status.publicLive == nil, model.canReadPublicChat {
                        SecondaryButton(title: "コメントを読む", icon: .comment, action: onPublicChat).padding(.horizontal, Space.edge)
                    }
                }
                .padding(.trailing, keepClear)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                notices
            }
        }
    }

    private var filters: some View {
        let desk = model.live
        let shown = CommentFilter.allCases.filter { $0 != .suspects || (canManage && model.isOn(.chatModeration) && (!model.suspects.isEmpty || desk.filter == $0)) }
        return HStack(spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(shown, id: \.self) { filter in
                        let on = filter == desk.filter
                        Button { desk.filter = filter } label: {
                            Text(filter == .suspects && !model.suspects.isEmpty ? "\(filter.label) \(model.suspects.count)" : filter.label)
                                .textStyle(on ? .button : .row)
                                .foregroundStyle(on ? Paint.text : .text2)
                                .padding(.horizontal, 11)
                                .frame(minHeight: Space.touch)
                                .overlay(alignment: .top) { if on { SelectedMark() } }
                                .contentShape(.rect)
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.leading, 4)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            if canManage || !model.hidden.isEmpty { PageIcon(icon: .manage, label: "コメントの管理") { model.open(.restrictions) } }
        }
        .padding(.trailing, keepClear)
    }

    private var writeField: some View {
        Button(action: onWrite) {
            HStack(spacing: 10) {
                LineIcon(.comment, size: 22)
                Text("コメントを書く").textStyle(.row)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Paint.text2)
            .padding(.horizontal, 14)
            .frame(minHeight: Space.touch)
            .overlay { RoundedRectangle.button.strokeBorder(Paint.text2, lineWidth: Space.outline) }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .padding(.horizontal, Space.edge)
        .padding(.vertical, 8)
    }
}

private struct CommentList: View {
    let gifts: Gifts
    let keepClear: CGFloat
    let onOpen: (ChatEvent) -> Void

    @Environment(AppModel.self) private var model
    @TextScale private var scale
    @State private var position = ScrollPosition(edge: .bottom)
    /// いちばん下（新しい方）を見ているときだけ、新しいコメントに付いていく。
    @State private var atNewest = true
    /// 最後に見た、いちばん新しい物。
    @State private var seen: String?

    var body: some View {
        let filter = model.live.filter
        let events = filter == .suspects ? model.suspects.map { .text($0.event) } : model.comments.filter(filter.keeps)
        let reasons = Dictionary(model.suspects.map { ($0.event.id, $0.reason) }, uniquingKeysWith: { _, last in last })
        let owed = Set(gifts.owed.map(\.dedupeKey))
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                ForEach(events, id: \.dedupeKey) { event in
                    if owed.contains(event.dedupeKey) {
                        GiftTag(gift: event, onDark: true, onThanks: { model.thank(event) }, onOpen: { onOpen(event) }).padding(.trailing, 10)
                    } else {
                        CommentRow(event: event, isPinned: model.pinned?.dedupeKey == event.dedupeKey, reason: reasons[event.id], keepClear: keepClear) { onOpen(event) }
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height >= $0.contentSize.height - 60 } action: { _, now in
            atNewest = now
            if now { seen = events.last?.dedupeKey }
        }
        .onChange(of: events.last?.dedupeKey, initial: true) {
            guard atNewest else { return }
            position.scrollTo(edge: .bottom)
            seen = events.last?.dedupeKey
        }
        .onChange(of: filter) { position.scrollTo(edge: .bottom) }
        .overlay {
            if events.isEmpty {
                ViewThatFits(in: .vertical) {
                    if scale < stackedScale { EmptyState(title: emptyText(filter), art: .noComment) }
                    EmptyState(title: emptyText(filter))
                }
                .frame(maxHeight: .infinity)
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if !atNewest, !events.isEmpty {
                let unread = events.count - 1 - (events.lastIndex { $0.dedupeKey == seen } ?? events.count - 1)
                Button { withAnimation(Motion.viewSettle) { position.scrollTo(edge: .bottom) } } label: {
                    HStack(spacing: 6) {
                        LineIcon(.down, size: 18)
                        Words(unread > 0 ? "新しいコメント \(unread)" : "新しいコメントへ", .row)
                    }
                    .foregroundStyle(Paint.buttonText)
                    .padding(.horizontal, 16)
                    .frame(minHeight: Space.touch)
                    .background(Paint.button, in: CutShape(cut: Space.cutComment))
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .padding(10)
            }
        }
    }

    private func emptyText(_ filter: CommentFilter) -> String {
        switch model.chat.connection {
        case .connecting: "コメントを待っています"
        case .retrying: "コメントを読み直しています"
        case .quotaExhausted: "今日はこれ以上読めません"
        case .authRequired: "ログインし直すと読めます"
        default:
            switch filter {
            case .members: "メンバーのコメントはまだありません"
            case .suspects: "迷惑かもしれないコメントはありません"
            default: "コメントはまだありません"
            }
        }
    }
}

/// 投げ銭・加入だけの一覧。お礼がまだの物を古い順に、そのあとに、お礼を言った物を新しい順に。
private struct GiftList: View {
    let gifts: Gifts
    let onOpen: (ChatEvent) -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        let received = model.comments.filter { $0.isSupport && !$0.owesThanks }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if gifts.owed.isEmpty, gifts.thanked.isEmpty, received.isEmpty {
                    EmptyState(title: "投げ銭・加入はまだありません", note: "届くと、額に合わせた絵の札で出ます。お礼を言ったかどうかも、ここで分かります。")
                } else {
                    if let totals = supportText(model.status.support) { Words(totals, .note).foregroundStyle(Paint.text2).padding(.horizontal, Space.edge) }
                    heading("お礼まだ", gifts.owed.count, "古い順")
                    ForEach(gifts.owed, id: \.id) { gift in
                        GiftTag(gift: gift, onDark: true, onThanks: { model.thank(gift) }, onOpen: { onOpen(gift) }).padding(.trailing, 10)
                    }
                    if !gifts.thanked.isEmpty {
                        heading("お礼した", gifts.thanked.count, "新しい順").padding(.top, 10)
                        ForEach(gifts.thanked, id: \.id) { gift in ThankedRow(gift: gift, onOpen: { onOpen(gift) }, onUndo: { model.undoThanks(gift) }) }
                    }
                    ForEach(received, id: \.dedupeKey) { event in CommentRow(event: event, isPinned: false, reason: nil, keepClear: 0) { onOpen(event) } }
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 14)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func heading(_ text: String, _ count: Int, _ order: String) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 8) {
            Text(text).textStyle(.button)
            Text("\(count)").textStyle(.timer)
            Text(order).textStyle(.label).foregroundStyle(Paint.text2).padding(.leading, 6)
        }
        .padding(.horizontal, Space.edge)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct CommentRow: View {
    let event: ChatEvent
    let isPinned: Bool
    let reason: SpamReason?
    let keepClear: CGFloat
    let onOpen: () -> Void

    @Environment(AppModel.self) private var model
    @TextScale private var scale

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 0) {
                if let author = event.author {
                    HStack(spacing: 6) {
                        Text(author.displayName).textStyle(.label).foregroundStyle(Paint.text2).lineLimit(1)
                        if let role = author.role {
                            Text(role).textStyle(.key).padding(.horizontal, 5).overlay { Rectangle().stroke(Paint.text, lineWidth: 1.2) }.fixedSize()
                        }
                        if isPinned { LineIcon(.pin, size: 14, label: "配信に固定中") }
                        Text(timeText(epochMs: event.publishedAtMs)).textStyle(.key).foregroundStyle(Paint.text2).fixedSize()
                    }
                }
                if let reason { Text(reason.text).textStyle(.label).foregroundStyle(Paint.danger) }
                if let headline = event.headline {
                    HStack(spacing: 12) {
                        if case .gift(let gift) = event { GiftImage(gift: gift) }
                        Text(headline).font(font)
                    }
                }
                if event.hasBody { Text(event.body).font(font).foregroundStyle(event.author == nil ? Paint.text2 : .text) }
            }
            .foregroundStyle(Paint.text)
            .multilineTextAlignment(.leading)
            .padding(.leading, Space.edge)
            .padding(.trailing, Space.edge + keepClear)
            .frame(maxWidth: .infinity, minHeight: Space.touch, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .disabled(event.author == nil)
        .accessibilityElement(children: .combine)
        .accessibilityHint("操作を開く")
        .accessibilityIdentifier("comment")
    }

    private var font: Font { TextKind.comment.font(scale: min(scale, TextKind.comment.spec.most) * CGFloat(model.settings.commentScale)) }
}

/// 顔の絵の代わり。1人ごとに画像を取りに行かない（配信中の通信と熱を増やさないため）。
struct InitialIcon: View {
    let author: ChatAuthor

    var body: some View {
        // 起動のたびに変わる `hashValue` では、同じ人の色が変わってしまう。
        let hue = author.channelId.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 360
        let name = author.displayName.drop { $0 == "@" }
        Text(name.first.map(String.init) ?? "？")
            .textStyle(.label)
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(Color(hue: Double(hue) / 360, saturation: 0.5, brightness: 0.5), in: .button)
            .accessibilityHidden(true)
    }
}

/// コメントを書く。書いているあいだも、映像とコメントが上に見える。
struct WritePanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var sending = false
    @FocusState private var typing: Bool

    /// YouTube のチャットの上限。
    private static let maxLength = 200

    var body: some View {
        let ready = !sending && !text.allSatisfy(\.isWhitespace)
        BottomPanel(title: "コメントを書く", onClose: onClose) {
            // どの名前で、どの配信に書き込むか。
            ActingChannel(broadcastTitle: model.status.broadcast?.title).frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .bottom, spacing: 8) {
                TextField("コメントを書く", text: $text, prompt: hint("ここに書く"), axis: .vertical)
                    .lineLimit(1...4)
                    .submitLabel(.send)
                    .focused($typing)
                    .field()
                    .onChange(of: text) {
                        // 縦に伸びる欄では、確定のキーが改行として届く。
                        if text.contains(where: \.isNewline) {
                            text = text.filter { !$0.isNewline }
                            send()
                        }
                        let kept = LiveApp.clipped(text, to: Self.maxLength)
                        if kept != text { text = kept }
                    }
                Button(action: send) {
                    LineIcon(.send)
                        .foregroundStyle(ready ? Paint.buttonText : .text2)
                        .frame(width: 64, height: 56)
                        .background(ready ? Paint.button : .sunk, in: .button)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("送る")
                .disabled(!ready)
            }
        }
        .onAppear { typing = true }
    }

    private func send() {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sending, !body.isEmpty else { return }
        sending = true
        Task {
            if await model.send(body) { text = "" }
            sending = false
        }
    }
}
