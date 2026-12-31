import LiveApp
import LiveCore
import SwiftUI

/// コメントの管理（F-10・F-33）。迷惑かもしれないコメント・まかせている人・止めた人・隠した人・Studio への道。
struct RestrictionsScreen: View {
    /// 一度に見せる件数。残りは、上から片づけると出てくる。
    private static let shownSuspects = 5

    @Environment(AppModel.self) private var model
    @State private var removing: Moderator?

    var body: some View {
        let broadcast = model.status.broadcast
        ScrollPage(title: "コメントの管理", yellow: true) {
            HeadPlace {
                Text("歩いているあいだ、\n見てくれている人").textStyle(.heading).accessibilityAddTraits(.isHeader)
                if broadcast != nil, let moderators = model.moderators {
                    Words(moderators.isEmpty ? "まだ、だれにもまかせていません" : "いま \(moderators.count)人にまかせています", .row)
                }
            } picture: { shrink in ArtImage(.armband).frame(width: 112 * shrink) }
            if broadcast != nil {
                DevelopedWithYouTube()
                if model.isOn(.chatModeration), !model.suspects.isEmpty { suspects }
                moderators
                PageSection("書き込みを止めた人")
                if model.restrictions.isEmpty { PageNote("この配信で止めた人はいません。") }
                ForEach(model.restrictions) { restriction in
                    PersonRow(author: restriction.author, detail: restriction.untilEpochMs.map { "\(timeText(epochMs: $0)) まで書けません" } ?? "解除するまで書けません", action: "解除") {
                        model.release(restriction)
                    }
                }
            }
            PageSection("隠した人")
            PageNote(model.hidden.isEmpty ? "まだいません。コメントを触ると、その人を隠せます。" : "この端末と配信の画面に出しません。配信が終わると元に戻ります。")
            ForEach(model.hidden, id: \.channelId) { author in PersonRow(author: author, action: "戻す") { model.show(author) } }
            if let broadcast {
                PageSection("ほかの設定")
                LinkRow(title: "YouTube Studio を開く", url: studioURL(broadcast.id), icon: .web, note: "低速モード・メンバー限定・ブロックは、Studio で変えられます")
                ActingChannel(broadcastTitle: broadcast.title).padding(.horizontal, Space.edge).padding(.vertical, 12)
            }
        }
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
        .confirm("\(removing?.name ?? "") をモデレーターから外しますか", isPresented: isPresented($removing), note: model.actingText(), yes: "外す") {
            if let removing { model.removeModerator(removing) }
        }
    }

    @ViewBuilder
    private var suspects: some View {
        PageSection("迷惑かも")
        Text("外すかどうかは、あなたが決めます。").textStyle(.row).foregroundStyle(Paint.ink)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.edge).padding(.vertical, 12).background(Paint.yellow)
        ForEach(model.suspects.suffix(Self.shownSuspects).reversed(), id: \.event.id) { SuspectCard(suspect: $0) }
    }

    @ViewBuilder
    private var moderators: some View {
        PageSection("まかせている人（モデレーター）")
        if let moderators = model.moderators {
            if moderators.isEmpty { PageNote("コメントを触ると、その人にまかせられます。") }
            ForEach(moderators) { moderator in
                PersonRow(author: ChatAuthor(channelId: moderator.channelId, displayName: moderator.name), action: "外す") { removing = moderator }
            }
        } else {
            PageNote("読み込んでいます。")
        }
    }
}

/// 迷惑かもしれない1件。端末は選び出すだけで、どうするかは配信者が決める。
private struct SuspectCard: View {
    let suspect: SpamSuspect

    @Environment(AppModel.self) private var model
    @TextScale private var scale
    @State private var banning = false

    var body: some View {
        let event = suspect.event
        let keys = scale > 1.2 ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(event.author.displayName).textStyle(.row).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Words(timeText(epochMs: event.publishedAtMs), .note).foregroundStyle(Paint.text2)
            }
            .accessibilityElement(children: .combine)
            // 破った紙に載せて、配信に出すコメントと見分けられるようにする。
            Text(event.text).textStyle(.row).foregroundStyle(Paint.ink).lineLimit(4)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .padding(.horizontal, 26)
                .padding(.vertical, 18)
                .background { if let paper = Art.tagTorn.image { Image(uiImage: paper).resizable().accessibilityHidden(true) } }
            HStack(spacing: 8) {
                LineIcon(.warning, size: 20)
                Text(suspect.reason.text).textStyle(.label)
            }
            keys {
                SecondaryButton(title: "問題ない") { model.notSpam(.text(event)) }
                SecondaryButton(title: "5分止める") {
                    model.restrict(event.author, durationSec: 300)
                    model.notSpam(.text(event))
                }
                PrimaryButton(title: "追放する", color: Paint.red) { banning = true }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Space.edge)
        .padding(.vertical, 14)
        .groove()
        .confirm(
            "\(event.author.displayName) を追放しますか", isPresented: $banning,
            note: "\(model.actingText())。このチャンネルのチャットに書き込めなくなります。ここから、いつでも解除できます。\n\n追放する人: \(OfficialPages.channel(event.author.channelId).absoluteString)",
            yes: "追放する"
        ) {
            model.restrict(event.author, durationSec: nil)
            model.notSpam(.text(event))
        }
    }
}

/// 1人と、その人への1つの操作。操作は下線つきの字にして、名前より目立たせない。
private struct PersonRow: View {
    let author: ChatAuthor
    var detail: String?
    let action: String
    let onAction: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Avatar(name: author.displayName, key: author.channelId)
            VStack(alignment: .leading, spacing: 0) {
                ChannelLink(author: author)
                if let detail { Words(detail, .note).foregroundStyle(Paint.text2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            Button(action: onAction) {
                Text(action).textStyle(.button).fixedSize().padding(.bottom, 2).overlay(alignment: .bottom) { Paint.text.frame(height: 2) }
                    .padding(.horizontal, Space.edge)
                    .frame(minHeight: Space.touch)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("\(author.displayName)を\(action)")
        }
        .padding(.leading, Space.edge)
        .padding(.vertical, 8)
        .groove()
    }
}
