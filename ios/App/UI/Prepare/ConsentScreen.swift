import LiveApp
import LiveCore
import SwiftUI

/// はじめの画面と、使い始める前の同意（YouTube と両ストアの決まり）。
struct ConsentScreen: View {
    @Environment(AppModel.self) private var model
    @TextScale private var scale

    private var again: Bool { model.settings.consentVersion > 0 }

    /// 絵の丘と同じ墨の面にして、丘がそのまま面につながるようにする。
    private static let ink: SurfaceColors = {
        var colors = SurfaceColors.video
        colors.panel = StudioTokens.ink
        return colors
    }()

    var body: some View {
        GeometryReader { space in
            let full = space.size.height + space.safeAreaInsets.top
            if space.size.width > space.size.height {
                HStack(spacing: 0) {
                    WelcomePicture().ignoresSafeArea().frame(width: space.size.width * 0.41)
                    VStack(spacing: 0) {
                        ScrollView { agreement }.scrollCue()
                        decide
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ScrollView {
                        // 絵の下に、名前と「同意して始める」がいつも見えているだけの高さを残す。
                        if !again { WelcomePicture().frame(height: max(full - 350 * min(scale, 1.5), 180)) }
                        agreement
                    }
                    .ignoresSafeArea(edges: again ? [] : .top)
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollCue()
                    decide
                }
            }
        }
        .background { Paint.panel.ignoresSafeArea() }
        .foregroundStyle(Paint.text)
        .environment(\.surface, Self.ink)
        .environment(\.colorScheme, .dark)
        .environment(\.rowEdge, Space.edge)
    }

    private var agreement: some View {
        VStack(alignment: .leading, spacing: 0) {
            if again {
                Head(title: "プライバシーポリシーか利用規約が変わりました", note: model.services.legal.changes)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    BigTitle(appName, by: 1.5)
                    BigTitle("片手で持って、そのまま配信。", .heading, by: 1.1)
                    Words("見るのは一瞬、直すのは親指ひとつ。").foregroundStyle(Paint.text2)
                }
                .padding(.horizontal, 22)
                .padding(.top, 10)
                .padding(.bottom, 14)
            }
            VStack(alignment: .leading, spacing: 0) {
                PageNote("カメラの映像とマイクの音を、この端末から YouTube へ送ります。アプリを離れると、映像は待機の絵に替わり、マイクの音は配信を終えるまで送り続けます。")
                PageNote("YouTube の API を使います。ログインすると、あなたのチャンネルの配信とコメントを、このアプリから操作できます。")
                PageNote("設定・配信の記録・録画は、この端末の中に残します。コメントのうち、投げ銭とメンバー加入だけは28日残します。")
                DocumentRows()
                OfficialLinks()
            }
            .padding(.horizontal, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var decide: some View {
        VStack(alignment: .leading, spacing: 9) {
            PrimaryButton(title: "同意して始める", color: .yellow) { model.consent() }
            Words("プライバシーポリシーと利用規約に同意すると、YouTube の利用規約にも同意したことになります。", .small).foregroundStyle(Paint.text2)
        }
        .frame(maxWidth: pageWidth)
        .padding(.horizontal, Space.edge)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Paint.panel)
    }
}
