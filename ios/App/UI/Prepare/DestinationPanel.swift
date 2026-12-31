import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import PhotosUI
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
            SendingTo(title: "配信キーで配信", note: "題と公開範囲は YouTube で決めます", art: .key)
            HStack(spacing: 12) {
                LineIcon(.check).foregroundStyle(Paint.text)
                Text("配信キーを保存してあります").frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                SecondaryButton(title: "入れ直す") { editing = true }
                SecondaryButton(title: "消す", color: Paint.danger) { model.deleteStreamKey() }
            }
        } else {
            SendingTo(title: "配信キーを貼る", note: "YouTube Studio の「ライブ配信」にある配信キーを貼り付けてください。", art: .key)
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
            HStack(alignment: .top, spacing: 12) {
                LineIcon(.lock, size: 22).padding(.top, 2)
                VStack(alignment: .leading, spacing: 0) {
                    Text("キーは暗号にして、この端末だけに保存します").textStyle(.row)
                    Text("ほかの人に見せないでください。同じキーで、だれでも配信できます。").textStyle(.note).foregroundStyle(Paint.text2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 6)
        }
    }
}

private struct AccountSection: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @State private var title = ""

    var body: some View {
        if model.auth != .signedIn {
            SendingTo(title: "YouTube の配信先につなぐ", note: "ログインすると、題と公開範囲を決めて始められます。コメントもこのアプリで読めます。", art: .connect)
            GoogleSignInButton { model.signIn() }
        } else {
            ListedAs(title: title, channel: model.account.channel?.title ?? (model.account.loading ? "読み込んでいます" : "YouTube"))
            DevelopedWithYouTube()
            if let problem = model.account.problem { NoticeBar(text: problem) }
            if !model.account.active.isEmpty { activeBroadcasts }
            VStack(spacing: 2) {
                heading("題")
                TextField("題", text: $title, prompt: hint("題"))
                    .field()
                    .accessibilityIdentifier("title")
                    .onAppear { title = model.settings.title }
                    .onChange(of: title) {
                        let kept = oneLine(title, maxTitle)
                        if kept != title { title = kept }
                        if kept != model.settings.title { model.change { $0.title = kept } }
                    }
                Words("\(title.utf16.count) / \(maxTitle)", .small).foregroundStyle(Paint.text2).frame(maxWidth: .infinity, alignment: .trailing)
            }
            VStack(spacing: 6) {
                heading("見られる人")
                Choice(options: Privacy.allCases, selected: model.settings.privacy, label: privacyText) { choice in model.change { $0.privacy = choice } }
                Note(text: audience)
            }
            KidsChoice()
            VStack(spacing: 0) {
                SettingRow(title: "説明・カテゴリ・遅れ", icon: .document) { open(.setup) }
                SettingRow(title: "日時を決めて予約する", icon: .calendar) { open(.reservations) }
                SettingRow(title: "配信するアカウントを替える", icon: .person) { model.signIn(switching: true) }
                SettingRow(title: "YouTube から読み直す", icon: .history) { model.refreshAccount() }
            }
            PrimaryButton(title: "決める", action: onClose)
                .disabled(title.allSatisfy(\.isWhitespace) || model.settings.madeForKids == nil)
        }
    }

    private func heading(_ text: String) -> some View { Text(text).textStyle(.label).frame(maxWidth: .infinity, alignment: .leading) }

    private var audience: String {
        switch model.settings.privacy {
        case .public: "だれでも見つけて見られます。"
        case .unlisted: "URL を知っている人だけが見られます。検索には出ません。"
        case .private: "自分だけが見られます。試すときに使います。"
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
        Text("子ども向けの内容ですか").textStyle(.label).frame(maxWidth: .infinity, alignment: .leading)
        Choice(options: [false, true], selected: model.settings.madeForKids, label: { $0 ? "子ども向け" : "子ども向けではない" }) { choice in
            model.change { $0.madeForKids = choice }
        }
    }
}

/// 盤面の頭。どこへ送るかを、絵と1文で示す。
private struct SendingTo: View {
    let title: String
    let note: String
    let art: Art

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).textStyle(.heading).accessibilityAddTraits(.isHeader)
            Text(note).textStyle(.note)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 14)
        .padding(.leading, Space.edge)
        .padding(.trailing, 128)
        .frame(maxWidth: .infinity, minHeight: 116, alignment: .leading)
        // 絵の高さに合わせて板を高くしない。
        .overlay(alignment: .bottomTrailing) { ArtImage(art).frame(width: 112, height: 108).padding(.trailing, 8) }
        .background(Paint.panel)
        .onYellow()
    }
}

/// 視聴者の一覧での見え方。題とサムネイルを替えると、ここもすぐ変わる。
private struct ListedAs: View {
    let title: String
    let channel: String

    @Environment(AppModel.self) private var model
    @TextScale private var scale
    @State private var photo: PhotosPickerItem?

    var body: some View {
        let chosen = model.settings.thumbnailAssetId
        let layout = scale > 1.5 ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        let picture = ThumbnailPicture(chosen: chosen)
        VStack(alignment: .leading, spacing: 8) {
            Text("視聴者の一覧には、こう出ます").textStyle(.label)
            layout {
                PhotosPicker(selection: $photo, matching: .images) { picture }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel(chosen == nil ? "サムネイルを選ぶ" : "サムネイルを替える")
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.allSatisfy(\.isWhitespace) ? "題がまだありません" : title).textStyle(.row).lineLimit(3)
                    Text(channel).textStyle(.small).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if chosen == nil { Text("サムネイルを選ばなければ、YouTube が映像から作ります。").textStyle(.small) }
        }
        .padding(Space.edge)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Paint.panel)
        .onYellow()
        .onChange(of: photo) {
            guard let photo else { return }
            self.photo = nil
            Task {
                guard let data = try? await photo.loadTransferable(type: Data.self), let jpeg = await Pictures.thumbnail(data) else {
                    return model.say("この画像は使えません")
                }
                await model.setThumbnail(jpeg: jpeg)
            }
        }
    }
}

private struct ThumbnailPicture: View {
    let chosen: String?

    var body: some View {
        Color.clear
            .overlay {
                if let chosen {
                    AssetImage(id: chosen, pixels: 640).scaledToFill()
                } else {
                    // 選んでいなければ、YouTube が映像から作る。それまでの場所は、いまの空で埋める。
                    GeometryReader { space in
                        let height = space.size.width * 1.78
                        ArtImage(skyArt(hourOf(.now)), mode: .fill).frame(width: space.size.width, height: height).offset(y: (space.size.height - height) * 0.36)
                    }
                }
            }
            .frame(width: 162, height: 91)
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 4) {
                    LineIcon(.image, size: 15)
                    Text(chosen == nil ? "選ぶ" : "替える").textStyle(.key)
                }
                .foregroundStyle(Paint.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Paint.slab, in: CutShape(corner: .topLeading, cut: Space.cutComment))
            }
            .padding(3)
            .background(Paint.white)
            .contentShape(.rect)
    }
}
