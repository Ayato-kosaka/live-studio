import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 配信中に、題と公開範囲を変える・URL を渡す。
struct BroadcastPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var title = ""
    @State private var privacy = Privacy.unlisted

    var body: some View {
        BottomPanel(title: "題と公開範囲", onClose: onClose) {
            if let broadcast = model.status.broadcast {
                TextField("題", text: $title, prompt: hint("題")).field().onChange(of: title) {
                    let kept = oneLine(title, maxTitle)
                    if kept != title { title = kept }
                }
                Choice(options: Privacy.allCases, selected: privacy, label: privacyText) { privacy = $0 }
                ActingChannel()
                PrimaryButton(title: "変える") {
                    model.updateBroadcast(title: title.trimmingCharacters(in: .whitespacesAndNewlines), privacy: privacy)
                    onClose()
                }
                .disabled(title.allSatisfy(\.isWhitespace) || (title == broadcast.title && privacy == broadcast.privacy))
                if let url = URL(string: broadcast.watchUrl) {
                    ShareLink(item: url) { SecondaryLabel(title: "視聴 URL を送る", icon: .share) }.buttonStyle(PressStyle())
                }
            }
        }
        .onAppear {
            title = model.status.broadcast?.title ?? ""
            privacy = model.status.broadcast?.privacy ?? .unlisted
        }
    }
}
