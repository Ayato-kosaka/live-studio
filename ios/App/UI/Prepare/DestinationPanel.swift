import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

let maxTitle = 100

/// 配信先・題・公開範囲。ログインの設定が無い版では、配信キーだけを出す。
struct DestinationPanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        BottomPanel(title: "配信先", onClose: onClose) {
            if model.canUseAccount {
                Choice(options: [Destination.account, .streamKey], selected: model.destination, label: { $0 == .account ? "YouTube にログイン" : "配信キー" }) { choice in
                    model.change { $0.destination = choice }
                }
            }
            if model.destination == .account { AccountSection(onClose: onClose) } else { StreamKeySection(onClose: onClose) }
        }
    }
}

struct StreamKeySection: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var editing = false
    @State private var key = ""
    @State private var wrong = false

    var body: some View {
        if model.hasKey, !editing {
            HStack(spacing: 12) {
                LineIcon(.check).foregroundStyle(Paint.text)
                Text("配信キーを保存してあります").frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                SecondaryButton(title: "入れ直す") { editing = true }
                SecondaryButton(title: "消す", color: Paint.danger) { model.deleteStreamKey() }
            }
        } else {
            Note(text: "YouTube Studio の「ライブ配信」にある配信キーを貼り付けてください。")
            SecureField("配信キー", text: $key, prompt: hint("配信キー"))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .field()
                .accessibilityIdentifier("streamKey")
                .onChange(of: key) { wrong = false }
                // 途中で閉じても、入れかけのキーを残さない。
                .onDisappear { key = "" }
            if wrong { Note(text: "配信キーの形ではありません。もう一度写してください。", color: Paint.danger) }
            PrimaryButton(title: "保存する") {
                Task { if await model.saveStreamKey(key) { onClose() } else { wrong = true } }
            }
            .disabled(key.allSatisfy(\.isWhitespace))
            Note(text: "キーは暗号にして、この端末だけに保存します。ほかの人に見せないでください。")
        }
    }
}

private struct AccountSection: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var title = ""

    var body: some View {
        if model.auth != .signedIn {
            Note(text: "ログインすると、題と公開範囲を決めて始められます。コメントもこのアプリで読めます。")
            GoogleSignInButton { model.signIn() }
        } else {
            HStack(spacing: 12) {
                LineIcon(.person).foregroundStyle(Paint.text2)
                Text(model.account.channel?.title ?? (model.account.loading ? "読み込んでいます" : "YouTube"))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("切り替える") { model.signIn(switching: true) }.textStyle(.label).frame(minHeight: 44)
                Button { model.refreshAccount() } label: { LineIcon(.history).frame(width: 44, height: 44) }
                    .accessibilityLabel("読み直す")
            }
            DevelopedWithYouTube()
            if let problem = model.account.problem { NoticeBar(text: problem) }
            if !model.account.active.isEmpty { activeBroadcasts }
            TextField("題", text: $title, prompt: hint("題"))
                .field()
                .accessibilityIdentifier("title")
                .onAppear { title = model.settings.title }
                .onChange(of: title) {
                    let kept = oneLine(title, maxTitle)
                    if kept != title { title = kept }
                    if kept != model.settings.title { model.change { $0.title = kept } }
                }
            Text("\(title.utf16.count) / \(maxTitle)")
                .textStyle(.small)
                .foregroundStyle(Paint.text2)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Choice(options: Privacy.allCases, selected: model.settings.privacy, label: privacyText) { choice in model.change { $0.privacy = choice } }
            KidsChoice()
            HStack(spacing: 10) {
                SecondaryButton(title: "くわしい設定", icon: .sliders) { open(.setup) }
                SecondaryButton(title: "予約", icon: .calendar) { open(.reservations) }
            }
            PrimaryButton(title: "決める", action: onClose)
                .disabled(title.allSatisfy(\.isWhitespace) || model.settings.madeForKids == nil)
        }
    }

    private func open(_ screen: AppScreen) {
        onClose()
        model.open(screen)
    }

    @ViewBuilder
    private var activeBroadcasts: some View {
        SectionTitle(title: "いま配信中の枠")
        ForEach(model.account.active) { broadcast in
            LabeledAction(label: broadcast.title, value: broadcast.autoStop ? "映像が途切れると終わる設定です" : privacyText(broadcast.privacy)) {
                SecondaryButton(title: "続きから") {
                    onClose()
                    model.start(broadcast)
                }
            }
        }
        SectionTitle(title: "新しい配信")
    }
}

/// YouTube が必ず答えさせる問い。選ぶまでは、どちらも選ばれていない。
struct KidsChoice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("子ども向けの内容ですか").textStyle(.note).frame(maxWidth: .infinity, alignment: .leading)
        Choice(options: [false, true], selected: model.settings.madeForKids, label: { $0 ? "子ども向け" : "子ども向けではない" }) { choice in
            model.change { $0.madeForKids = choice }
        }
    }
}
