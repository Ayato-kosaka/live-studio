import LiveApp
import LiveCore
import SwiftUI

/// コメントの管理（F-10・F-33）。書き込みを止めた人・モデレーター・Studio への道。
struct RestrictionsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var removing: Moderator?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "隠した人")
                Note(text: model.hidden.isEmpty ? "まだいません。コメントを触ると、その人を隠せます。" : "この端末と配信の画面に出しません。配信が終わると元に戻ります。")
                ForEach(model.hidden, id: \.channelId) { author in
                    person(author, nil) { SecondaryButton(title: "戻す") { model.show(author) } }
                }
                if let broadcast = model.status.broadcast {
                    ActingChannel(broadcastTitle: broadcast.title).padding(.top, 12)
                    SectionTitle(title: "書き込みを止めた人")
                    if model.restrictions.isEmpty { Note(text: "この配信で止めた人はいません。") }
                    ForEach(model.restrictions) { restriction in
                        person(restriction.author, restriction.untilEpochMs.map { "\(timeText(epochMs: $0)) まで" } ?? "解除するまで") {
                            SecondaryButton(title: "解除") { model.release(restriction) }
                        }
                    }
                    SectionTitle(title: "モデレーター").padding(.top, 12)
                    DevelopedWithYouTube()
                    if let moderators = model.moderators {
                        if moderators.isEmpty { Note(text: "まだいません。コメントを触ると、その人をモデレーターにできます。") }
                        ForEach(moderators) { moderator in
                            person(ChatAuthor(channelId: moderator.channelId, displayName: moderator.name), nil) { SecondaryButton(title: "外す") { removing = moderator } }
                        }
                    } else {
                        Note(text: "読み込んでいます。")
                    }
                    SectionTitle(title: "ほかの設定").padding(.top, 12)
                    Note(text: "低速モード・メンバー限定・ブロックは YouTube Studio で変えられます。")
                    Link(destination: studioURL(broadcast.id)) { SecondaryLabel(title: "YouTube Studio を開く", icon: .openLink) }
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
        .confirm("\(removing?.name ?? "") をモデレーターから外しますか", isPresented: isPresented($removing), note: model.actingText(), yes: "外す") {
            if let removing { model.removeModerator(removing) }
        }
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
