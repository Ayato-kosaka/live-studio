import LiveApp
import LiveCore
import SwiftUI

/// 規約とプライバシーポリシーの行。
struct DocumentRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(LegalDocument.allCases, id: \.self) { document in SettingRow(title: document.title, icon: .document) { model.open(.legal(document)) } }
    }
}

struct OfficialLinks: View {
    var body: some View {
        LinkRow(title: "YouTube の利用規約", url: OfficialPages.youtubeTerms)
        LinkRow(title: "Google のプライバシーポリシー", url: OfficialPages.googlePrivacy)
    }
}

/// 規約と、預けた許可の行き先。何を受け取らないかを先に言う。
struct RulesScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollPage(title: "規約と許可") {
            Head(title: "映像も声もコメントも、\nわたしたちは受け取りません", note: "この端末から YouTube へ、直接届きます。設定と記録と録画は、この端末の中だけに残ります。")
            PageSection("読む")
            DocumentRows()
            OfficialLinks()
            PageSection("取り消す")
            SettingRow(title: "許可の取り消し方", note: "YouTube の操作・カメラ・マイク・規約への同意", icon: .key) { model.open(.revoke) }
            if model.canSignIn || model.canReadPublicChat { DevelopedWithYouTube().padding(.top, 24) }
        }
    }
}

/// 本文を端末の中から読む。
struct LegalScreen: View {
    let document: LegalDocument

    @Environment(AppModel.self) private var model

    var body: some View {
        let legal = model.services.legal
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let url = legal.url(document) {
                    Link(destination: url) { SecondaryLabel(title: "公開のページを開く", icon: .openLink) }.padding(Space.edge)
                } else {
                    NoticeBar(text: "公開前の案です。【 】は公開までに決まります。", tone: .info)
                }
                ForEach(Array(legal.blocks(document).enumerated()), id: \.offset) { _, block in
                    if block.kind != .title { text(block) }
                }
            }
            .padding(.bottom, 28)
            .frame(maxWidth: pageWidth)
            .frame(maxWidth: .infinity)
        }
        .scrollCue()
        .page(document.title)
        .environment(\.rowEdge, Space.edge)
    }

    @ViewBuilder
    private func text(_ block: LegalBlock) -> some View {
        let line = Text(attributed(block)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.edge)
        switch block.kind {
        case .title, .heading: PageSection(block.spans.map(\.text).joined(), kind: .heading, color: .text).padding(.bottom, 2)
        case .subheading: line.textStyle(.row).padding(.top, 8).accessibilityAddTraits(.isHeader)
        case .text: line.textStyle(.body)
        case .item: line.textStyle(.body).padding(.leading, 10)
        }
    }

    private func attributed(_ block: LegalBlock) -> AttributedString {
        var line = AttributedString(block.kind == .item ? "・" : "")
        for span in block.spans {
            var part = AttributedString(span.text)
            if span.bold == true { part.inlinePresentationIntent = .stronglyEmphasized }
            if let url = span.url.flatMap(URL.init(string:)) {
                part.link = url
                part.underlineStyle = .single
            }
            line += part
        }
        return line
    }
}

/// 許可と同意を取り消す道。
struct RevokeScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollPage(title: "許可の取り消し方") {
            if model.canSignIn {
                PageSection("YouTube の操作")
                PageNote("「設定」の「YouTube からログアウト」で、このアプリへの許可も取り消し、この端末に残した YouTube の題・URL・数も消します。Google の設定からも、いつでも取り消せます。")
                LinkRow(title: "Google の設定を開く", url: OfficialPages.googlePermissions, icon: .openLink)
            }
            PageSection("カメラ・マイクなど")
            PageNote("端末の設定で取り消せます。カメラとマイクの許可が無いと、配信できません。")
            if let settings = URL(string: UIApplication.openSettingsURLString) { LinkRow(title: "端末の設定を開く", url: settings, icon: .openLink) }
            PageSection("プライバシーポリシーと利用規約への同意")
            PageNote("ログアウトしてからアプリを削除すると、取り下げられます。端末の中のデータを消しても、YouTube にある配信とコメントは消えません。YouTube のアプリか YouTube Studio で消してください。")
        }
    }
}
