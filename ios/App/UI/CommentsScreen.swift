import LiveApp
import LiveCore
import SwiftUI

/// 映像の上に流す、新しいコメント。触ると一覧を開く。
struct CommentOverlayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let recent = model.comments.suffix(8)
            Button { model.open(.comments) } label: {
                if recent.isEmpty {
                    Pill {
                        Image(systemName: "text.bubble")
                        Text("コメント")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(recent, id: \.dedupeKey) { CommentLineView(event: $0, scale: CGFloat(model.settings.commentScale)) }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .clipped()
                        // 上へ流れて消えていくところを、切れて見えないようにぼかす。
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18)], startPoint: .top, endPoint: .bottom))
                        YouTubeLogo().background(Palette.scrim, in: .rect(cornerRadius: 12))
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("コメントを開く")
            if let pinned = model.pinned {
                Button { model.unpin() } label: {
                    Pill(color: Palette.accent) {
                        Image(systemName: "pin.fill")
                        Text(pinned.shortText).lineLimit(1)
                        Image(systemName: "xmark")
                    }
                    .foregroundStyle(Palette.onAccent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("固定中: \(pinned.shortText)")
                .accessibilityHint("固定を外す")
            }
        }
    }
}

extension ChatEvent {
    /// 1行で言うとき。
    var shortText: String { body.allSatisfy(\.isWhitespace) ? headline ?? "" : body }
}

private struct CommentLineView: View {
    let event: ChatEvent
    let scale: CGFloat

    var body: some View {
        let support = event.isSupport
        text(support)
            .font(.system(size: 14 * scale))
            .foregroundStyle(support ? Palette.onWarning : Palette.text)
            .lineLimit(3)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(support ? Palette.warning : Palette.scrim, in: .rect(cornerRadius: 12))
    }

    private func text(_ support: Bool) -> Text {
        var line = AttributedString()
        if let author = event.author {
            // 映像の上では、名前より本文を読めるようにする。
            let name = author.displayName
            var part = AttributedString(name.count <= 12 ? name : name.prefix(11) + "…")
            part.foregroundColor = support ? Palette.onWarning : Palette.accent
            part.inlinePresentationIntent = .stronglyEmphasized
            line += part
        }
        if let headline = event.headline {
            var part = AttributedString("  \(headline)")
            part.inlinePresentationIntent = .stronglyEmphasized
            line += part
        }
        if !event.body.allSatisfy(\.isWhitespace) { line += AttributedString("  \(event.body)") }
        return Text(line)
    }
}

private enum CommentFilter: CaseIterable {
    case all
    case support
    case suspect
}

/// コメントの一覧。固定・送信・投稿者の管理（F-10）。
struct CommentsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var filter = CommentFilter.all
    @State private var picked: ChatEvent?
    @State private var position = ScrollPosition(edge: .bottom)
    /// いちばん下（新しい方）を見ているときだけ、新しいコメントに付いていく。
    @State private var atNewest = true

    private var canManage: Bool { model.status.broadcast?.liveChatId != nil }

    private var events: [ChatEvent] {
        switch filter {
        case .all: model.comments
        case .support: model.comments.filter(\.isSupport)
        case .suspect: model.suspects.map { .text($0.event) }
        }
    }

    var body: some View {
        let events = events
        let reasons = Dictionary(model.suspects.map { ($0.event.id, $0.reason) }, uniquingKeysWith: { _, last in last })
        VStack(spacing: 10) {
            DevelopedWithYouTube()
            Choice(options: filters, selected: filter, label: label) { filter = $0 }.padding(.horizontal, 20)
            // 何も無いときは、真ん中の文が同じことを言う。
            if !events.isEmpty, let text = model.status.chatStalledText {
                NoticeBar(text: text, tone: .info, icon: "text.bubble").padding(.horizontal, 20)
            }
            if filter == .support, let totals = supportText(model.status.support) {
                Text(totals).font(.subheadline).monospacedDigit().foregroundStyle(Palette.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
            }
            if let pinned = model.pinned { PinnedBar(event: pinned) }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(events, id: \.dedupeKey) { event in
                        CommentRow(event: event, isPinned: model.pinned?.dedupeKey == event.dedupeKey, reason: reasons[event.id]) { picked = event }
                    }
                }
                .padding(.vertical, 8)
            }
            .scrollPosition($position)
            .defaultScrollAnchor(.bottom)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height >= $0.contentSize.height - 60 } action: { _, now in
                atNewest = now
            }
            .onChange(of: events.last?.dedupeKey) { if atNewest { position.scrollTo(edge: .bottom) } }
            .overlay { if events.isEmpty { EmptyState(icon: "text.bubble", title: emptyText) } }
            .overlay(alignment: .bottom) {
                if !atNewest {
                    Button { withAnimation { position.scrollTo(edge: .bottom) } } label: {
                        Pill(color: Palette.accent) {
                            Image(systemName: "chevron.down")
                            Text("新しいコメントへ")
                        }
                        .foregroundStyle(Palette.onAccent)
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .padding(10)
                }
            }
            // URL から読んでいるだけの配信には、書き込めない。
            if model.status.publicLive == nil { Composer(enabled: canManage) }
        }
        .page("コメント")
        .toolbar {
            if canManage || !model.hidden.isEmpty {
                Button { model.open(.restrictions) } label: { Image(systemName: "person.badge.shield.checkmark") }.accessibilityLabel("コメントの管理")
            }
        }
        .sheet(item: Binding(get: { picked.map(PickedComment.init) }, set: { picked = $0?.event })) { picked in
            CommentPanel(event: picked.event, reason: reasons[picked.event.id]) { self.picked = nil }
                .presentationDetents([.medium, .large])
                .presentationBackground(Palette.surface)
        }
    }

    private struct PickedComment: Identifiable {
        let event: ChatEvent
        var id: String { event.dedupeKey }
    }

    private var filters: [CommentFilter] {
        CommentFilter.allCases.filter { $0 != .suspect || (canManage && model.isOn(.chatModeration)) }
    }

    private func label(_ filter: CommentFilter) -> String {
        switch filter {
        case .all: "すべて"
        case .support: "投げ銭・加入"
        case .suspect: model.suspects.isEmpty ? "迷惑かも" : "迷惑かも \(model.suspects.count)"
        }
    }

    private var emptyText: String {
        switch model.chat.connection {
        case .connecting: return "コメントを待っています"
        case .retrying: return "コメントを読み直しています"
        case .quotaExhausted: return "今日はこれ以上読めません"
        case .authRequired: return "ログインし直すと読めます"
        default: break
        }
        return switch filter {
        case .all: "コメントはまだありません"
        case .support: "投げ銭・加入はまだありません"
        case .suspect: "迷惑かもしれないコメントはありません"
        }
    }
}

private struct PinnedBar: View {
    let event: ChatEvent

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "pin.fill").foregroundStyle(Palette.accent).accessibilityLabel("配信に固定中")
            VStack(alignment: .leading, spacing: 2) {
                if let author = event.author { Text(author.displayName).font(.caption.weight(.medium)).foregroundStyle(Palette.accent) }
                Text(event.shortText).font(.subheadline).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { model.unpin() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                .accessibilityLabel("固定を外す")
        }
        .padding(.leading, 14)
        .background(Palette.accentDark, in: .rect(cornerRadius: 14))
        .padding(.horizontal, 20)
    }
}

private struct CommentRow: View {
    let event: ChatEvent
    let isPinned: Bool
    let reason: SpamReason?
    let onOpen: () -> Void

    var body: some View {
        if let author = event.author {
            Button(action: onOpen) {
                HStack(alignment: .top, spacing: 12) {
                    InitialIcon(author: author)
                    if event.isSupport {
                        content(author, Palette.onWarning, Palette.onWarning)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Palette.warning, in: .rect(cornerRadius: 14))
                    } else {
                        content(author, Palette.text, Palette.textMuted)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("操作を開く")
            .padding(.horizontal, 20)
            .padding(.vertical, 7)
        } else {
            Text(event.shortText)
                .foregroundStyle(Palette.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 7)
        }
    }

    private func content(_ author: ChatAuthor, _ main: Color, _ muted: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(author.displayName).font(.caption.weight(.medium)).foregroundStyle(muted).lineLimit(1)
                if let role = author.role { Text(role).font(.caption2).foregroundStyle(event.isSupport ? main : Palette.accent) }
                if isPinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(event.isSupport ? main : Palette.accent).accessibilityLabel("配信に固定中") }
                Text(timeText(epochMs: event.publishedAtMs)).font(.caption2.monospacedDigit()).foregroundStyle(muted)
            }
            if let reason { Text(reason.text).font(.caption.weight(.medium)).foregroundStyle(Palette.warning) }
            if let headline = event.headline {
                HStack(spacing: 12) {
                    if case .gift(let gift) = event { GiftImage(gift: gift) }
                    Text(headline).font(.headline)
                }
            }
            if !event.body.allSatisfy(\.isWhitespace) { Text(event.body) }
        }
        .foregroundStyle(main)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 顔の絵の代わり。1人ごとに画像を取りに行かない（配信中の通信と熱を増やさないため）。
struct InitialIcon: View {
    let author: ChatAuthor

    var body: some View {
        // 起動のたびに変わる `hashValue` では、同じ人の色が変わってしまう。
        let hue = author.channelId.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 360
        let name = author.displayName.drop { $0 == "@" }
        Text(name.first.map(String.init) ?? "？")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(Color(hue: Double(hue) / 360, saturation: 0.5, brightness: 0.5), in: .circle)
            .accessibilityHidden(true)
    }
}

/// ギフトの絵。取れないとき・本体が熱いときは印にする。
private struct GiftImage: View {
    let gift: ChatEvent.Gift

    @Environment(AppModel.self) private var model

    var body: some View {
        let cool = model.status.quality.map { $0.thermalLevel < .hot } ?? true
        AsyncImage(url: cool ? gift.imageUrl.flatMap(URL.init(string:)) : nil) { image in
            image.resizable().scaledToFit()
        } placeholder: {
            Image(systemName: "gift.fill")
                .foregroundStyle(Palette.onWarning)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.onWarning.opacity(0.12), in: .rect(cornerRadius: 12))
        }
        .frame(width: 48, height: 48)
        .accessibilityHidden(true)
    }
}

private struct Composer: View {
    let enabled: Bool

    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var sending = false

    /// YouTube のチャットの上限。
    private static let maxLength = 200

    var body: some View {
        let blank = text.allSatisfy(\.isWhitespace)
        // どの名前で、どの配信に書き込むか。
        if enabled { ActingChannel(broadcastTitle: model.status.broadcast?.title).padding(.horizontal, 20) }
        HStack(alignment: .bottom, spacing: 6) {
            TextField("コメントを書く", text: $text, axis: .vertical)
                .lineLimit(1...4)
                .submitLabel(.send)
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
                Image(systemName: "paperplane.fill")
                    .foregroundStyle(blank ? Palette.textMuted : Palette.accent)
                    .frame(width: 48, height: 48)
            }
            .accessibilityLabel("送る")
            .disabled(blank || sending)
        }
        .disabled(!enabled)
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }

    private func send() {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled, !sending, !body.isEmpty else { return }
        sending = true
        Task {
            if await model.send(body) { text = "" }
            sending = false
        }
    }
}

/// 1件のコメントと、その人への操作。
private struct CommentPanel: View {
    let event: ChatEvent
    let reason: SpamReason?
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var timing = false
    @State private var banning = false
    @State private var appointing = false

    /// 書き込みを止める長さ。YouTube に渡せるのは24時間まで。
    private static let durations: [Int64] = [60, 300, 600, 1_800, 3_600, 86_400]

    var body: some View {
        if let author = event.author {
            Panel(title: "コメント", onClose: onClose) {
                ChannelLink(author: author).frame(maxWidth: .infinity, alignment: .leading)
                Text(event.shortText).frame(maxWidth: .infinity, alignment: .leading)
                let isPinned = model.pinned?.dedupeKey == event.dedupeKey
                PrimaryButton(title: isPinned ? "固定を外す" : "配信に固定する", icon: "pin.fill") {
                    if isPinned { model.unpin() } else { model.pin(event) }
                    onClose()
                }
                HideAndReport(author: author, onDone: onClose)
                // 自分とモデレーターは止められない（YouTube の決まり）。
                if model.status.broadcast?.liveChatId != nil, !author.isOwner, !author.isModerator, model.isOn(.chatModeration) { actions(author) }
                let others = model.comments.filter { $0.author?.channelId == author.channelId && $0.dedupeKey != event.dedupeKey }.suffix(5)
                if !others.isEmpty {
                    SectionLabel(title: "この人のコメント")
                    ForEach(others.reversed(), id: \.dedupeKey) { Text($0.shortText).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
            .alert("\(author.displayName) を追放しますか", isPresented: $banning) {
                Button("追放する", role: .destructive) {
                    model.restrict(author, durationSec: nil)
                    onClose()
                }
                Button("やめる", role: .cancel) {}
            } message: { Text("\(model.actingText())。このチャンネルのチャットに書き込めなくなります。「コメントの管理」から解除できます。\n\n追放する人: \(OfficialPages.channel(author.channelId).absoluteString)") }
            .alert("\(author.displayName) をモデレーターにしますか", isPresented: $appointing) {
                Button("モデレーターにする") {
                    model.addModerator(author)
                    onClose()
                }
                Button("やめる", role: .cancel) {}
            } message: { Text("\(model.actingText())。これからの配信でも、コメントを消したり、人を止めたりできるようになります。\n\n任せる人: \(OfficialPages.channel(author.channelId).absoluteString)") }
        }
    }

    @ViewBuilder
    private func actions(_ author: ChatAuthor) -> some View {
        ActingChannel(broadcastTitle: model.status.broadcast?.title)
        HStack(spacing: 10) {
            SecondaryButton(title: "コメントを消す", icon: "trash") {
                model.deleteComment(event)
                onClose()
            }
            SecondaryButton(title: "しばらく止める", icon: "hourglass") { timing.toggle() }
        }
        if timing {
            Note(text: "止める長さ")
            FlowLayout {
                ForEach(Self.durations, id: \.self) { seconds in
                    ChoiceChip(title: durationText(ms: seconds * 1_000), selected: false) {
                        model.restrict(author, durationSec: seconds)
                        onClose()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        SecondaryButton(title: "この人を追放する", icon: "nosign", color: Palette.danger) { banning = true }
        if model.canUseAccount { SecondaryButton(title: "モデレーターにする", icon: "person.badge.shield.checkmark") { appointing = true } }
        if reason != nil, event.isText {
            SecondaryButton(title: "迷惑ではない", icon: "checkmark") {
                model.notSpam(event)
                onClose()
            }
        }
    }
}

/// コメントの管理（F-10・F-33）。書き込みを止めた人・モデレーター・Studio への道。
struct RestrictionsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var removing: Moderator?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel(title: "隠した人")
                Note(text: model.hidden.isEmpty ? "まだいません。コメントを触ると、その人を隠せます。" : "この端末と配信の画面に出しません。配信が終わると元に戻ります。")
                ForEach(model.hidden, id: \.channelId) { author in
                    person(author, nil) { SecondaryButton(title: "戻す") { model.show(author) } }
                }
                if let broadcast = model.status.broadcast {
                    ActingChannel(broadcastTitle: broadcast.title).padding(.top, 12)
                    SectionLabel(title: "書き込みを止めた人")
                    if model.restrictions.isEmpty { Note(text: "この配信で止めた人はいません。") }
                    ForEach(model.restrictions) { restriction in
                        person(restriction.author, restriction.untilEpochMs.map { "\(timeText(epochMs: $0)) まで" } ?? "解除するまで") {
                            SecondaryButton(title: "解除") { model.release(restriction) }
                        }
                    }
                    SectionLabel(title: "モデレーター").padding(.top, 12)
                    DevelopedWithYouTube()
                    if let moderators = model.moderators {
                        if moderators.isEmpty { Note(text: "まだいません。コメントを触ると、その人をモデレーターにできます。") }
                        ForEach(moderators) { moderator in
                            person(ChatAuthor(channelId: moderator.channelId, displayName: moderator.name), nil) { SecondaryButton(title: "外す") { removing = moderator } }
                        }
                    } else {
                        Note(text: "読み込んでいます。")
                    }
                    SectionLabel(title: "ほかの設定").padding(.top, 12)
                    Note(text: "低速モード・メンバー限定・ブロックは YouTube Studio で変えられます。")
                    Link(destination: studioURL(broadcast.id)) { SecondaryLabel(title: "YouTube Studio を開く", icon: "arrow.up.right.square") }
                }
            }
            .padding(20)
        }
        .page("コメントの管理")
        .task {
            // 1回の読み取りが高いので、配信のあいだは1回だけ読む。
            if model.moderators == nil, model.status.broadcast != nil { await model.loadModerators() }
        }
        .task {
            while !Task.isCancelled {
                model.moderation?.dropExpired()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .alert("\(removing?.name ?? "") をモデレーターから外しますか", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { moderator in
            Button("外す", role: .destructive) { model.removeModerator(moderator) }
            Button("やめる", role: .cancel) {}
        } message: { _ in Text(model.actingText()) }
    }

    private func person(_ author: ChatAuthor, _ detail: String?, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 12) {
            InitialIcon(author: author)
            VStack(alignment: .leading, spacing: 0) {
                ChannelLink(author: author)
                if let detail { Note(text: detail) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            action().fixedSize()
        }
    }
}
