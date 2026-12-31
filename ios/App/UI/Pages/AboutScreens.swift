import LiveApp
import LiveCore
import SwiftUI

/// お知らせ（F-15）。
struct NoticesScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let notices = model.remote.notices
        Group {
            if notices.isEmpty, !model.hasUpdate {
                EmptyPage(heading: "お知らせはありません", text: "新しい版や、大事な変更があると、ここに出ます。") {
                    ArtImage(.horn).containerRelativeFrame(.horizontal) { width, _ in min(width * 0.72, 300) }
                }
                .page("お知らせ")
                .yellowBar()
            } else {
                ScrollPage(title: "お知らせ") {
                    if model.hasUpdate { NoticeBar(text: "新しい版があります。App Store から更新してください。", tone: .info) }
                    // いちばん新しい1つを、頭に大きく出す。
                    ForEach(notices) { notice in
                        if notice.id == notices.first?.id {
                            HeadPlace(standing: false) { NoticeText(notice: notice) } picture: { ArtImage(.horn).frame(width: 112 * $0) }
                        } else {
                            NoticeText(notice: notice).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.edge).padding(.vertical, 16).groove()
                        }
                    }
                }
            }
        }
        .task(id: notices.map(\.id)) { if !notices.isEmpty { model.markNoticesRead() } }
    }
}

private struct NoticeText: View {
    let notice: Notice

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Words(notice.date.replacingOccurrences(of: "-", with: "/"), .label).foregroundStyle(Paint.text2)
            Words(notice.title, .heading).accessibilityAddTraits(.isHeader)
            if !notice.body.allSatisfy(\.isWhitespace) { Words(notice.body) }
            if let text = notice.url, text.hasPrefix("https://"), let url = URL(string: text) {
                Link(destination: url) { SecondaryLabel(title: "くわしく見る", icon: .openLink) }.padding(.top, 6)
            }
        }
    }
}

/// 要望を送る（F-15）。付ける中身を、送る前に全部見せる。
struct FeedbackScreen: View {
    @Environment(AppModel.self) private var model
    @State private var kind = FeedbackKind.problem
    @State private var text = ""
    @State private var withDevice = true
    @State private var sending = false

    private var device: String { "\(model.services.app.deviceModel) / \(model.services.app.osVersion)" }

    private var feedback: Feedback {
        Feedback(
            kind: kind, text: text.trimmingCharacters(in: .whitespacesAndNewlines), appVersion: model.services.app.version, device: withDevice ? device : nil
        )
    }

    private var asked: String {
        switch kind {
        case .problem: "何をしたときに、どうなりましたか"
        case .request: "どんなときに、何ができるとよいですか"
        case .other: "聞かせたいこと"
        }
    }

    var body: some View {
        let blank = text.allSatisfy(\.isWhitespace)
        ScrollPage(title: "要望を送る") {
            Head(title: "歩いていて困ったこと、\n聞かせてください", art: .ear, width: 104)
            VStack(alignment: .leading, spacing: 8) {
                Choice(options: [.problem, .request, .other], selected: kind, label: \.label) { kind = $0 }
                Text(asked).textStyle(.label).padding(.top, 10).accessibilityHidden(true)
                TextField(asked, text: $text, prompt: Text(""), axis: .vertical)
                    .lineLimit(6...14)
                    .field()
                    .onChange(of: text) {
                        let kept = LiveApp.clipped(text, to: Feedback.maxLength)
                        if kept != text { text = kept }
                    }
                Words("\(countText(Int64(text.utf16.count))) / \(countText(Int64(Feedback.maxLength)))字", .small)
                    .foregroundStyle(Paint.text2)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, Space.edge)
            .padding(.vertical, 16)
            SwitchRow(
                title: "端末の名前を付ける", note: "\(device) / 版 \(model.services.app.version)。映像・声・コメント・配信キーは入りません", isOn: withDevice
            ) { withDevice = $0 }
            PageNote("返事が要るときは、文の中に連絡先を書いてください。")
        }
        .footer {
            Group {
                if model.services.feedback.sendsDirectly {
                    PrimaryButton(title: sending ? "送っています" : "送る", icon: .send, action: send).disabled(blank || sending)
                } else {
                    ShareLink(item: feedback.asText) { SecondaryLabel(title: "送り先を選ぶ", icon: .share, color: Paint.text) }
                        .buttonStyle(PressStyle())
                        .disabled(blank)
                }
            }
        }
    }

    private func send() {
        sending = true
        Task {
            let sent = await model.send(feedback)
            sending = false
            model.say(sent ? "送りました" : "送れませんでした。回線を確かめてください")
            if sent { model.back() }
        }
    }
}

/// アプリに入っている部品。正本は `NOTICE.md`。
struct LicensesScreen: View {
    private struct Part: Identifiable {
        let name, license, url: String
        /// 書体だけが持つ、見本の字と、使用許諾の全文（書体と一緒に配る決まり）。
        var sample: String?
        var terms: String?
        var id: String { name }
    }

    private static let fonts = [
        Part(name: "M PLUS 1p（文字の書体）", license: "SIL Open Font License 1.1", url: "https://github.com/coz-m/MPLUS_FONTS", sample: "坂道から、夕日まで", terms: "OFL-MPLUS1p"),
        Part(
            name: "Barlow Semi Condensed（数字の書体）", license: "SIL Open Font License 1.1", url: "https://github.com/jpt/barlow", sample: "2:14:08",
            terms: "OFL-BarlowSemiCondensed"
        ),
    ]
    private static let parts = [
        Part(name: "LiteRT（顔の点を読む）", license: "Apache License 2.0。中に Eigen を含む", url: "https://github.com/google-ai-edge/LiteRT"),
        Part(name: "Eigen（LiteRT の中）", license: "Mozilla Public License 2.0。変えずに使っています。ソースはここから", url: "https://gitlab.com/libeigen/eigen"),
        Part(name: "MediaPipe（顔のモデル）", license: "Apache License 2.0", url: "https://github.com/google-ai-edge/mediapipe"),
    ]

    @Environment(\.night) private var night

    var body: some View {
        ScrollPage(title: "使っている部品") {
            Head(title: "だれかが作って、\n分けてくれた物でできています", note: "\(Self.fonts.count + Self.parts.count)つの部品。押すと、元の場所を開きます。")
            PageSection("書体")
            ForEach(Self.fonts) { part in
                Link(destination: URL(string: part.url)!) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let sample = part.sample {
                            if sample.first?.isNumber == true { BigNumber(text: sample) } else { BigTitle(sample, .heading, by: 1.35) }
                        }
                        Text(part.name).textStyle(.row)
                        Words(part.license, .note).foregroundStyle(Paint.text2)
                    }
                    .foregroundStyle(Paint.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.edge)
                    .padding(.vertical, 14)
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                if let terms = part.terms {
                    DisclosureGroup {
                        Text(Self.text(terms)).textStyle(.small).foregroundStyle(Paint.text2).frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        Text("使用許諾の全文").textStyle(.label).frame(minHeight: Space.touch)
                    }
                    .tint(night ? StudioTokens.white : StudioTokens.ink)
                    .padding(.horizontal, Space.edge)
                    .groove()
                }
            }
            PageSection("動かしている部品")
            ForEach(Self.parts) { part in
                Link(destination: URL(string: part.url)!) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(part.name).textStyle(.row)
                            Words(part.license, .note).foregroundStyle(Paint.text2)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        LineIcon(.openLink, size: 20).foregroundStyle(Paint.text2)
                    }
                    .foregroundStyle(Paint.text)
                    .padding(.horizontal, Space.edge)
                    .padding(.vertical, 10)
                    .frame(minHeight: 64)
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
            }
        }
    }

    private static func text(_ file: String) -> String {
        Bundle.main.url(forResource: file, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }
}
