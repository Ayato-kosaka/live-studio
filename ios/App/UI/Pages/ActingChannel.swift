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
            Note(text: model.actingText(on: broadcastTitle)).frame(maxWidth: .infinity, alignment: .leading)
            if model.account.channel == nil, !model.account.loading {
                Button { model.refreshAccount() } label: { Text("読み直す").textStyle(.button).underline().frame(minWidth: Space.touch, minHeight: Space.touch).contentShape(.rect) }
                    .buttonStyle(PressStyle())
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
                Text(author.displayName).textStyle(.row).underline().multilineTextAlignment(.leading)
                LineIcon(.openLink, size: 16)
            }
            .foregroundStyle(Paint.text)
            .frame(minHeight: Space.touch)
            .contentShape(.rect)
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
            SecondaryButton(title: "この人を隠す", icon: .eyeOff) {
                model.hide(author)
                onDone()
            }
            if let url = model.watchingUrl {
                SecondaryButton(title: "YouTube に報告する", icon: .openLink) { reporting = true }
                    .confirm(
                        "YouTube で報告します", isPresented: $reporting,
                        note: "YouTube のアプリで開いた配信のチャットから、このコメントを押して「報告」を選んでください。離れているあいだ、配信には待機の絵が出ます。",
                        yes: "YouTube を開く", danger: false
                    ) { openURL(url) }
            }
        }
    }
}
