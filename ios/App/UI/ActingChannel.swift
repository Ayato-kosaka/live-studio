import LiveApp
import LiveCore
import SwiftUI

/// どの配信に、どのチャンネルとして操作するか（YouTube の決まり）。送る・消す・止める・枠を変える所には、必ず添える。
/// 名前を読めていなくても操作は止めない。配信中に、荒らしを止められなくなる方が困る。
struct ActingChannel: View {
    var broadcastTitle: String?

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Note(text: model.actingText(on: broadcastTitle))
            if model.account.channel == nil, !model.account.loading {
                Button("読み直す") { model.refreshAccount() }.font(.subheadline).frame(minHeight: 44)
            }
        }
    }
}

/// 相手のチャンネルへのリンク。
struct ChannelLink: View {
    let author: ChatAuthor

    var body: some View {
        Link(destination: OfficialPages.channel(author.channelId)) {
            HStack(spacing: 6) {
                Text(author.displayName).underline().multilineTextAlignment(.leading)
                Image(systemName: "arrow.up.right.square").font(.footnote).accessibilityHidden(true)
            }
            .foregroundStyle(Palette.accent)
            .frame(minHeight: 44)
        }
        .accessibilityHint("YouTube でチャンネルを開きます")
    }
}

/// 見たくない人を隠す・YouTube に報告する。ログインしていなくても、割り当てが無くても使える。
struct HideAndReport: View {
    let author: ChatAuthor
    let onDone: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var reporting = false

    var body: some View {
        if !author.isOwner {
            SecondaryButton(title: "この人を隠す", icon: "eye.slash") {
                model.hide(author)
                onDone()
            }
            if let url = model.watchingUrl {
                SecondaryButton(title: "YouTube に報告する", icon: "arrow.up.right.square") { reporting = true }
                    .alert("YouTube で報告します", isPresented: $reporting) {
                        Button("YouTube を開く") { openURL(url) }
                        Button("やめる", role: .cancel) {}
                    } message: {
                        Text("YouTube のアプリで開いた配信のチャットから、このコメントを押して「報告」を選んでください。離れているあいだ、配信には待機の絵が出ます。")
                    }
            }
        }
    }
}
