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
                    Text(again ? "プライバシーポリシーか\n利用規約が変わりました" : "使い始める前に\n確かめてください").textStyle(.title).accessibilityAddTraits(.isHeader)
                    if again, !changes.isEmpty { point(changes) }
                    point("カメラの映像とマイクの音を、この端末から YouTube へ送ります。アプリを離れると、映像は待機の絵に替わり、マイクの音は配信を終えるまで送り続けます。")
                    point("YouTube の API を使います。ログインすると、あなたのチャンネルの配信とコメントを、このアプリから操作できます。")
                    point("設定・配信の記録・録画は、この端末の中に残します。コメントのうち、投げ銭とメンバー加入だけは28日残します。")
                    VStack(spacing: 0) {
                        ForEach(LegalDocument.allCases, id: \.self) { document in
                            Button { model.open(.legal(document)) } label: { LegalRow(title: document.title, icon: .document) }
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Paint.panel.ignoresSafeArea())
        .onPanel()
    }

    private func point(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("・").accessibilityHidden(true)
            Text(text)
        }
    }
}
