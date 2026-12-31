import LiveApp
import LiveCore
import SwiftUI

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
            DevelopedWithYouTube().padding(.vertical, 8)
            Choice(options: filters, selected: filter, label: label) { filter = $0 }.padding(.horizontal, 20)
            // 何も無いときは、真ん中の文が同じことを言う。
            if !events.isEmpty, let text = model.status.chatStalledText {
                NoticeBar(text: text, tone: .info, icon: .comment).padding(.horizontal, 20)
            }
            if filter == .support, let totals = supportText(model.status.support) {
                Text(totals).textStyle(.note).monospacedDigit().foregroundStyle(Paint.text2)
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
            .overlay { if events.isEmpty { EmptyState(title: emptyText, art: filter == .all ? .noComment : nil) } }
            .overlay(alignment: .bottom) {
                if !atNewest {
                    Button { withAnimation(Motion.viewSettle) { position.scrollTo(edge: .bottom) } } label: {
                        SlabTag {
                            LineIcon(.down, size: 16)
                            Text("新しいコメントへ")
                        }
                        .frame(minHeight: Space.touch)
                    }
                    .buttonStyle(PressStyle())
                    .padding(10)
                }
            }
            // URL から読んでいるだけの配信には、書き込めない。
            if model.status.publicLive == nil { Composer(enabled: canManage) }
        }
        .page("コメント")
        .toolbar {
            if canManage || !model.hidden.isEmpty {
                Button { model.open(.restrictions) } label: { LineIcon(.manage) }.accessibilityLabel("コメントの管理")
            }
        }
        .panel(item: Binding(get: { picked.map { PickedComment(event: $0) } }, set: { picked = $0?.event }), dim: true) { picked in
            CommentPanel(event: picked.event, reason: reasons[picked.event.id]) { self.picked = nil }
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
            LineIcon(.pin, label: "配信に固定中")
            VStack(alignment: .leading, spacing: 2) {
                if let author = event.author { Text(author.displayName).textStyle(.label).foregroundStyle(Paint.text) }
                Text(event.shortText).textStyle(.note).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { model.unpin() } label: { LineIcon(.close).frame(width: 44, height: 44) }
                .accessibilityLabel("固定を外す")
        }
        .padding(.leading, 14)
        .background(Paint.sunk, in: .button)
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
                        content(author, .ink, .ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Paint.yellow, in: .button)
                    } else {
                        content(author, .text, .text2)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("操作を開く")
            .padding(.horizontal, 20)
            .padding(.vertical, 7)
        } else {
            Text(event.shortText)
                .foregroundStyle(Paint.text2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 7)
        }
    }

    private func content(_ author: ChatAuthor, _ main: Paint, _ muted: Paint) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(author.displayName).textStyle(.label).foregroundStyle(muted).lineLimit(1)
                if let role = author.role { Text(role).textStyle(.small) }
                if isPinned { LineIcon(.pin, size: 16, label: "配信に固定中") }
                Text(timeText(epochMs: event.publishedAtMs)).textStyle(.small).foregroundStyle(muted)
            }
            if let reason { Text(reason.text).textStyle(.label) }
            if let headline = event.headline {
                HStack(spacing: 12) {
                    if case .gift(let gift) = event { GiftImage(gift: gift) }
                    Text(headline).textStyle(.row)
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
            .textStyle(.label)
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(Color(hue: Double(hue) / 360, saturation: 0.5, brightness: 0.5), in: .button)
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
            LineIcon(.gift)
                .foregroundStyle(Paint.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Paint.ink.opacity(0.12), in: .button)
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
            TextField("コメントを書く", text: $text, prompt: hint("コメントを書く"), axis: .vertical)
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
                LineIcon(.send)
                    .foregroundStyle(blank ? Paint.text2 : .text)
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
