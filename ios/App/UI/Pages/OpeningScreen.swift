import LiveApp
import LiveCore
import SwiftUI

/// 配信の始めに流す1枚（F-22）。何が、どのくらい出て、次に何が映るか。
struct OpeningScreen: View {
    let sceneId: String

    @Environment(AppModel.self) private var model
    @State private var seconds: Float = 30

    private static let dial = DialScale(range: 5...600, step: 5, major: 6, spacing: 11)

    var body: some View {
        if let scene = model.scenes.scenes.first(where: { $0.id == sceneId }) {
            let now = model.scenes.opening.flatMap { $0.sceneId == sceneId ? $0 : nil }
            // 始まりの場面を使っているときは、時間が来ても同じ場面のまま。
            let next = model.scenes.active.flatMap { $0.id == sceneId ? nil : $0 }
            ScrollPage(title: "オープニング", yellow: true) {
                HStack(spacing: 12) {
                    framed(scene).frame(maxWidth: scene.orientation == .portrait ? 176 : 170)
                    LineIcon(.next, size: 36, label: "そのあと")
                    if let next { framed(next).frame(maxWidth: 138) } else { Text("同じ場面のまま").textStyle(.label) }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Space.edge)
                .padding(.vertical, 18)
                .background { Paint.yellow.padding(.horizontal, -400) }
                .onYellow()
                ValueDial(
                    label: "出しておく時間", value: seconds, scale: Self.dial, text: { durationText(ms: Int64($0) * 1_000) },
                    tickText: { clockText(ms: Int64($0) * 1_000) }, onChange: { seconds = $0 }
                )
                .padding(.top, 6)
                .padding(.bottom, 10)
                .groove()
                Words("時間が来ると、\(next.map { "「\($0.name)」に自動で替わります" } ?? "そのまま続きます")。声は、はじめから届きます。")
                    .padding(Space.edge)
                SettingRow(title: "この場面を直す", icon: .edit, value: scene.name) { model.edit(scene) }
                if now != nil {
                    SettingRow(title: "オープニングをやめる", note: "すぐ「\(model.scenes.active?.name ?? scene.name)」から始めます", icon: .undo) { choose(nil) }
                }
            }
            .footer { PrimaryButton(title: "これでよい") { choose(Opening(sceneId: sceneId, durationMs: Int64(seconds) * 1_000)) } }
            .onAppear { if let now { seconds = Float(now.durationMs / 1_000) } }
        }
    }

    private func choose(_ opening: Opening?) {
        model.setOpening(opening)
        model.back()
    }

    private func framed(_ scene: LiveScene) -> some View {
        SceneCanvas(scene: scene)
            .overlay(alignment: .bottomLeading) {
                Text(scene.name).textStyle(.small).lineLimit(1).foregroundStyle(StudioTokens.white).padding(.horizontal, 8).padding(.vertical, 3).background(StudioTokens.slab)
            }
            .modifier(Pasted(edge: 3))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(scene.name)
    }
}
