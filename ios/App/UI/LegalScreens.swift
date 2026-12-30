import LiveApp
import LiveCore
import SwiftUI

/// 使い始める前の同意（YouTube と両ストアの決まり）。
struct ConsentScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let again = model.settings.consentVersion > 0
        let changes = model.services.legal.changes
        VStack(spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(again ? "プライバシーポリシーか\n利用規約が変わりました" : "使い始める前に\n確かめてください").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    if again, !changes.isEmpty { point(changes) }
                    point("カメラの映像とマイクの音を、この端末から YouTube へ送ります。アプリを離れても、配信を終えるまで送り続けます。")
                    point("YouTube の API を使います。ログインすると、あなたのチャンネルの配信とコメントを、このアプリから操作できます。")
                    point("設定・配信の記録・録画は、この端末の中に残します。コメントのうち、投げ銭とメンバー加入だけは28日残します。")
                    VStack(spacing: 0) {
                        ForEach(LegalDocument.allCases, id: \.self) { document in
                            Button { model.open(.legal(document)) } label: { LegalRow(title: document.title, icon: "doc.text") }
                        }
                        OfficialLinks()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 40)
            }
            Note(text: "プライバシーポリシーと利用規約に同意すると、YouTube の利用規約にも同意したことになります。")
            PrimaryButton(title: "同意して始める") { model.consent() }
        }
        .frame(maxWidth: 480)
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(Palette.background.ignoresSafeArea())
    }

    private func point(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("・").foregroundStyle(Palette.accent).accessibilityHidden(true)
            Text(text)
        }
    }
}

private struct LegalRow: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(Palette.textMuted).frame(width: 26).accessibilityHidden(true)
            Text(title).foregroundStyle(Palette.text).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 48)
        .contentShape(.rect)
    }
}

private struct OfficialLinks: View {
    var body: some View {
        Link(destination: OfficialPages.youtubeTerms) { LegalRow(title: "YouTube の利用規約", icon: "arrow.up.right.square") }
        Link(destination: OfficialPages.googlePrivacy) { LegalRow(title: "Google のプライバシーポリシー", icon: "arrow.up.right.square") }
    }
}

/// 設定の「このアプリ」に並べる、規約とプライバシーと、許可の取り消し方。
struct LegalRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(LegalDocument.allCases, id: \.self) { document in
            Button { model.open(.legal(document)) } label: { LegalRow(title: document.title, icon: "doc.text") }
        }
        OfficialLinks()
        Button { model.open(.revoke) } label: { LegalRow(title: "許可の取り消し方", icon: "key") }
    }
}

/// 「developed with YouTube」のロゴ。決まりのとおり、形を変えず、余白を残し、押すと YouTube を開く。
struct DevelopedWithYouTube: View {
    var body: some View {
        Link(destination: OfficialPages.youtube) {
            // 素材の中に余白がある。文字の高さは約22pt（決まりは20px以上）。
            Image("DevelopedWithYouTube").resizable().scaledToFit().frame(width: 252, height: 90)
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel("developed with YouTube（YouTube を開く）")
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
                    Link(destination: url) { SecondaryLabel(title: "公開のページを開く", icon: "arrow.up.right.square") }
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
        case .title, .heading: line.font(.title3.bold()).padding(.top, 14).accessibilityAddTraits(.isHeader)
        case .subheading: line.font(.headline).padding(.top, 6)
        case .text, .item: line.font(.subheadline)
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
                    SectionLabel(title: "YouTube の操作")
                    Note(text: "「設定」の「YouTube からログアウト」で、このアプリへの許可も取り消し、この端末に残した YouTube の題・URL・数も消します。Google の設定からも、いつでも取り消せます。")
                    Link(destination: OfficialPages.googlePermissions) { SecondaryLabel(title: "Google の設定を開く", icon: "arrow.up.right.square") }
                }
                SectionLabel(title: "カメラ・マイクなど").padding(.top, 12)
                Note(text: "端末の設定で取り消せます。カメラとマイクの許可が無いと、配信できません。")
                if let settings = URL(string: UIApplication.openSettingsURLString) {
                    Link(destination: settings) { SecondaryLabel(title: "端末の設定を開く", icon: "arrow.up.right.square") }
                }
                SectionLabel(title: "プライバシーポリシーと利用規約への同意").padding(.top, 12)
                Note(text: "ログアウトしてからアプリを削除すると、取り下げられます。端末の中のデータを消しても、YouTube にある配信とコメントは消えません。YouTube のアプリか YouTube Studio で消してください。")
            }
            .padding(20)
        }
        .page("許可の取り消し方")
    }
}
