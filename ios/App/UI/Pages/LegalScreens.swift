import LiveApp
import LiveCore
import SwiftUI

struct LegalRow: View {
    let title: String
    let icon: AppIcon

    var body: some View {
        HStack(spacing: 12) {
            LineIcon(icon).foregroundStyle(Paint.text2).frame(width: 26)
            Text(title).foregroundStyle(Paint.text).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 48)
        .contentShape(.rect)
    }
}

struct OfficialLinks: View {
    var body: some View {
        Link(destination: OfficialPages.youtubeTerms) { LegalRow(title: "YouTube の利用規約", icon: .openLink) }
        Link(destination: OfficialPages.googlePrivacy) { LegalRow(title: "Google のプライバシーポリシー", icon: .openLink) }
    }
}

/// 設定の「このアプリ」に並べる、規約とプライバシーと、許可の取り消し方。
struct LegalRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(LegalDocument.allCases, id: \.self) { document in
            Button { model.open(.legal(document)) } label: { LegalRow(title: document.title, icon: .document) }
        }
        OfficialLinks()
        Button { model.open(.revoke) } label: { LegalRow(title: "許可の取り消し方", icon: .key) }
    }
}

/// 本文を端末の中から読む。
struct LegalScreen: View {
    let document: LegalDocument

    @Environment(AppModel.self) private var model

    var body: some View {
        let legal = model.services.legal
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if let url = legal.url(document) {
                    Link(destination: url) { SecondaryLabel(title: "公開のページを開く", icon: .openLink) }
                } else {
                    NoticeBar(text: "公開前の案です。【 】は公開までに決まります。", tone: .info)
                }
                ForEach(Array(legal.blocks(document).enumerated()), id: \.offset) { _, block in
                    if block.kind != .title { text(block) }
                }
            }
            .padding(20)
        }
        .page(document.title)
    }

    @ViewBuilder
    private func text(_ block: LegalBlock) -> some View {
        let line = Text(attributed(block)).frame(maxWidth: .infinity, alignment: .leading)
        switch block.kind {
        case .title, .heading: line.textStyle(.title).padding(.top, 14).accessibilityAddTraits(.isHeader)
        case .subheading: line.textStyle(.row).padding(.top, 6)
        case .text, .item: line.textStyle(.note)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.canSignIn {
                    SectionTitle(title: "YouTube の操作")
                    Note(text: "「設定」の「YouTube からログアウト」で、このアプリへの許可も取り消し、この端末に残した YouTube の題・URL・数も消します。Google の設定からも、いつでも取り消せます。")
                    Link(destination: OfficialPages.googlePermissions) { SecondaryLabel(title: "Google の設定を開く", icon: .openLink) }
                }
                SectionTitle(title: "カメラ・マイクなど").padding(.top, 12)
                Note(text: "端末の設定で取り消せます。カメラとマイクの許可が無いと、配信できません。")
                if let settings = URL(string: UIApplication.openSettingsURLString) {
                    Link(destination: settings) { SecondaryLabel(title: "端末の設定を開く", icon: .openLink) }
                }
                SectionTitle(title: "プライバシーポリシーと利用規約への同意").padding(.top, 12)
                Note(text: "ログアウトしてからアプリを削除すると、取り下げられます。端末の中のデータを消しても、YouTube にある配信とコメントは消えません。YouTube のアプリか YouTube Studio で消してください。")
            }
            .padding(20)
        }
        .page("許可の取り消し方")
    }
}
