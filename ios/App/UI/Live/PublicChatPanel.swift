import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 配信キーで配信しているときに、公開の配信の URL からコメントを読む（F-35）。
struct PublicChatPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var url = ""
    @State private var problem: String?
    @State private var searching = false

    var body: some View {
        BottomPanel(title: "コメントを読む", onClose: onClose) {
            if let live = model.status.publicLive {
                Text(live.title).frame(maxWidth: .infinity, alignment: .leading)
                DevelopedWithYouTube()
                Note(text: "この配信のコメントを読んでいます。")
                SecondaryButton(title: "読むのをやめる") {
                    model.stopPublicChat()
                    onClose()
                }
            } else {
                Note(text: "公開している配信の URL を入れると、ログインせずにコメントを読めます。")
                TextField("配信の URL", text: $url, prompt: hint("配信の URL"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .field()
                    .onChange(of: url) { problem = nil }
                if let problem { Note(text: problem, color: Paint.danger) }
                PrimaryButton(title: searching ? "探しています" : "読む") {
                    searching = true
                    Task {
                        problem = await model.readPublicChat(url)
                        searching = false
                        if problem == nil { onClose() }
                    }
                }
                .disabled(searching || url.allSatisfy(\.isWhitespace))
            }
        }
    }
}
