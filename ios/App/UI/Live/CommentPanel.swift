import LiveApp
import LiveCore
import SwiftUI

/// 1件のコメントと、その人への操作。
struct CommentPanel: View {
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
            BottomPanel(title: "コメント", onClose: onClose) {
                HStack(spacing: 10) {
                    ChannelLink(author: author)
                    if let role = author.role { Text(role).textStyle(.label) }
                    Text(timeText(epochMs: event.publishedAtMs)).textStyle(.label).foregroundStyle(Paint.text2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Words([event.headline, event.body.allSatisfy(\.isWhitespace) ? nil : event.body].compactMap(\.self).joined(separator: "\n"), .heading).frame(maxWidth: .infinity, alignment: .leading)
                LogoBand()
                let isPinned = model.pinned?.dedupeKey == event.dedupeKey
                PrimaryButton(title: isPinned ? "固定を外す" : "配信に固定する", icon: .pin) {
                    if isPinned { model.unpin() } else { model.pin(event) }
                    onClose()
                }
                HideAndReport(author: author, onDone: onClose)
                // 自分とモデレーターは止められない（YouTube の決まり）。
                if model.status.broadcast?.liveChatId != nil, !author.isOwner, !author.isModerator, model.isOn(.chatModeration) { actions(author) }
                let others = model.comments.filter { $0.author?.channelId == author.channelId && $0.dedupeKey != event.dedupeKey }.suffix(5)
                if !others.isEmpty {
                    SectionTitle(title: "この人のコメント")
                    ForEach(others.reversed(), id: \.dedupeKey) { Text($0.shortText).textStyle(.note).frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
            .confirm("\(author.displayName) を追放しますか", isPresented: $banning, note: "\(model.actingText())。このチャンネルのチャットに書き込めなくなります。「コメントの管理」から解除できます。\n\n追放する人: \(OfficialPages.channel(author.channelId).absoluteString)", yes: "追放する") {
                model.restrict(author, durationSec: nil)
                onClose()
            }
            .confirm("\(author.displayName) をモデレーターにしますか", isPresented: $appointing, note: "\(model.actingText())。これからの配信でも、コメントを消したり、人を止めたりできるようになります。\n\n任せる人: \(OfficialPages.channel(author.channelId).absoluteString)", yes: "モデレーターにする", danger: false) {
                model.addModerator(author)
                onClose()
            }
        }
    }

    @ViewBuilder
    private func actions(_ author: ChatAuthor) -> some View {
        ActingChannel(broadcastTitle: model.status.broadcast?.title)
        HStack(spacing: 10) {
            SecondaryButton(title: "コメントを消す", icon: .delete) {
                model.deleteComment(event)
                onClose()
            }
            SecondaryButton(title: "しばらく止める", icon: .wait) { timing.toggle() }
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
        SecondaryButton(title: "この人を追放する", icon: .ban, color: Paint.danger) { banning = true }
        if model.canUseAccount { SecondaryButton(title: "モデレーターにする", icon: .manage) { appointing = true } }
        if reason != nil, event.isText {
            SecondaryButton(title: "迷惑ではない", icon: .check) {
                model.notSpam(event)
                onClose()
            }
        }
    }
}
