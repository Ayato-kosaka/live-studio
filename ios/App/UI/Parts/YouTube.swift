import LiveApp
import LiveCore
import SwiftUI

/// YouTube から受け取ったもの（コメント・配信枠・数）を出す画面に置く出所。押すと YouTube を開く。
struct DevelopedWithYouTube: View {
    var body: some View {
        Link(destination: OfficialPages.youtube) { YouTubeLogo() }
            .frame(maxWidth: .infinity)
            .accessibilityLabel("developed with YouTube（YouTube を開く）")
    }
}

/// 「developed with YouTube」のロゴ。決まりのとおり、形も色も変えない。まわりの余白も素材の中にある。文字の高さは約22pt（決まりは20px以上）。
/// 素材の字は白なので、明るい面でも読めるように、いつも墨の板に載せる。
struct YouTubeLogo: View {
    var body: some View { Image("DevelopedWithYouTube").resizable().scaledToFit().frame(width: 199, height: 42).background(Paint.slab, in: .button) }
}

/// YouTube へ送るボタンのそばに必ず出す注意（YouTube API の利用規約 9.1。文は変えられない）。押すと、その規約を開く。
struct UploadNotice: View {
    let button: String
    /// そのボタンを、どう使うか。
    var act = "を押すと"

    var body: some View {
        Link(destination: OfficialPages.youtubeMobileTerms) {
            Text("「\(button)」\(act)、配信する内容が YouTube の利用規約（コミュニティ ガイドラインを含む。m.youtube.com/terms）に従っていると確約したことになります。ほかの人の著作権やプライバシーを侵害しないでください。")
                .textStyle(.small)
                .foregroundStyle(Paint.text2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityHint("YouTube の利用規約を開く")
    }
}

/// Google のログインのボタン。白い地・灰色の線・色の付いた「G」は、Google のブランドの決まり。
struct GoogleSignInButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image("GoogleG").resizable().frame(width: 20, height: 20).accessibilityHidden(true)
                Text("Google でログイン").textStyle(.row).foregroundStyle(Color(red: 31 / 255, green: 31 / 255, blue: 31 / 255))
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(.white, in: .rect(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Color(red: 116 / 255, green: 119 / 255, blue: 117 / 255)) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
