import LiveApp
import LiveCore
import SwiftUI

/// 場面の一覧（F-06）。
struct ScenesScreen: View {
    @Environment(AppModel.self) private var model
    @State private var orientation = Orientation.portrait
    @State private var name = ""
    @State private var adding = false
    @State private var naming: LiveScene?
    @State private var deleting: LiveScene?
    @State private var opening: LiveScene?

    var body: some View {
        let scenes = model.scenes
        let shown = scenes.scenes.filter { $0.orientation == orientation }
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: orientation == .portrait ? 148 : 220), spacing: 14)], spacing: 18) {
                ForEach(shown, id: \.id) { card($0) }
            }
            .padding(20)
        }
        .overlay { if shown.isEmpty { EmptyState(icon: "square.grid.2x2", title: "\(orientationText(orientation))の場面はまだありません") } }
        .safeAreaInset(edge: .top) {
            Choice(options: [Orientation.portrait, .landscape], selected: orientation, label: { "\(orientationText($0))の配信" }) { orientation = $0 }
                .padding(.horizontal, 20)
                .padding(.bottom, 6)
                .background(Palette.background)
        }
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: "場面を足す", icon: "plus") {
                name = ""
                adding = true
            }
            .padding(20)
        }
        .page("場面")
        .onAppear { orientation = scenes.active?.orientation ?? .portrait }
        .alert("新しい場面", isPresented: $adding) {
            nameField
            Button("決める") { if let name = entered { model.addScene(name: name, orientation: orientation) } }.disabled(entered == nil)
            Button("やめる", role: .cancel) {}
        }
        .alert("名前を変える", isPresented: isPresented($naming), presenting: naming) { scene in
            nameField
            Button("決める") { if let name = entered { model.renameScene(scene.id, to: name) } }.disabled(entered == nil)
            Button("やめる", role: .cancel) {}
        }
        .alert("「\(deleting?.name ?? "")」を消しますか", isPresented: isPresented($deleting), presenting: deleting) { scene in
            Button("消す", role: .destructive) { model.deleteScene(scene.id) }
            Button("やめる", role: .cancel) {}
        } message: { _ in Text("貼り付けたものも一緒に消えます。") }
        .sheet(isPresented: isPresented($opening)) {
            if let opening { OpeningPanel(sceneId: opening.id) { self.opening = nil }.presentationDetents([.medium, .large]) }
        }
    }

    private var nameField: some View {
        TextField("名前", text: $name).onChange(of: name) {
            let kept = oneLine(name, maxSceneName)
            if kept != name { name = kept }
        }
    }

    private var entered: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func card(_ scene: LiveScene) -> some View {
        let active = scene.id == model.scenes.activeSceneId
        let shape = RoundedRectangle(cornerRadius: 16)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if scene.orientation == model.scenes.active?.orientation { model.selectScene(scene.id) } else { model.say("配信の向きを変えると使えます") }
            } label: {
                SceneCanvas(scene: scene)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(active ? Palette.accent : Palette.outline, lineWidth: active ? 3 : 1) }
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(scene.name)
            .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(scene.name).font(.headline).lineLimit(1)
                    if active { Text("使っています").font(.caption.weight(.medium)).foregroundStyle(Palette.accent) }
                    if let opening = model.scenes.opening, opening.sceneId == scene.id {
                        Text("オープニング \(durationText(ms: opening.durationMs))").font(.caption.weight(.medium)).foregroundStyle(Palette.accent)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                menu(scene)
            }
        }
    }

    private func menu(_ scene: LiveScene) -> some View {
        Menu {
            Button("編集", systemImage: "pencil") { model.edit(scene) }
            Button("名前を変える", systemImage: "character.cursor.ibeam") {
                name = scene.name
                naming = scene
            }
            Button("複製", systemImage: "doc.on.doc") { model.duplicateScene(scene) }
            if model.isOn(.playlist) { Button("オープニングにする", systemImage: "forward.end") { opening = scene } }
            Button("消す", systemImage: "trash", role: .destructive) { deleting = scene }.disabled(model.scenes.scenes.count <= 1)
        } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect)
        }
        .foregroundStyle(Palette.text)
        .accessibilityLabel("\(scene.name)の操作")
    }
}

/// 選んだものがあるあいだ出し、閉じたら空にする。
func isPresented<Value: Sendable>(_ item: Binding<Value?>) -> Binding<Bool> {
    Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
}

/// 配信の始めに流す長さ（F-22）。
private struct OpeningPanel: View {
    let sceneId: String
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    private static let seconds: [Int64] = [10, 30, 60, 180, 300]

    var body: some View {
        let now = model.scenes.opening.flatMap { $0.sceneId == sceneId ? $0 : nil }
        Panel(title: "オープニング", onClose: onClose) {
            Note(text: "配信の始めにこの場面を映し、時間が来たら、使っている場面へ自動で移ります。")
            ForEach(Self.seconds, id: \.self) { seconds in
                ChoiceChip(title: durationText(ms: seconds * 1_000), selected: now?.durationMs == seconds * 1_000) {
                    choose(Opening(sceneId: sceneId, durationMs: seconds * 1_000))
                }
            }
            if now != nil { SecondaryButton(title: "オープニングをやめる") { choose(nil) } }
        }
    }

    private func choose(_ opening: Opening?) {
        model.setOpening(opening)
        onClose()
    }
}
