import LiveApp
import LiveCore
import SwiftUI

/// 場面の一覧（F-06）。押すと切り替わる。
struct ScenesScreen: View {
    @Environment(AppModel.self) private var model
    @TextScale private var scale
    @State private var orientation = Orientation.portrait
    @State private var adding = false
    @State private var naming: LiveScene?
    @State private var deleting: LiveScene?

    var body: some View {
        let using = model.scenes.active?.orientation
        let shown = model.scenes.scenes.filter { $0.orientation == orientation }
        // 字を大きくしているときは、名前が読めるように列を減らす。
        let least = (orientation == .portrait ? 104 : 150) * min(max(scale, 1), 1.5)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Choice(options: [Orientation.portrait, .landscape], selected: orientation, label: { "\(orientationText($0))の配信" }) { orientation = $0 }
                Words(
                    shown.isEmpty ? "\(orientationText(orientation))の場面はまだありません"
                        : orientation == using ? "押すと、その場面に切り替わります。映像は途切れません。" : "配信の向きを\(orientationText(orientation))に変えると使えます。", .note
                )
                .foregroundStyle(Paint.text2)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: least), spacing: 10, alignment: .top)], alignment: .leading, spacing: 18) {
                    ForEach(shown, id: \.id) { scene in SceneCard(scene: scene) { menu(scene) } }
                }
            }
            .padding(.horizontal, Space.edge)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollCue()
        .footer { SecondaryButton(title: "場面を足す", icon: .add) { adding = true } }
        .page("場面")
        .onAppear { orientation = using ?? .portrait }
        .panel(isPresented: $adding, dim: true) { NewScenePanel(orientation: orientation) { adding = false } }
        .panel(isPresented: isPresented($naming), dim: true) {
            if let scene = naming { NamePanel(title: "名前を変える", initial: scene.name, most: maxSceneName, onClose: { naming = nil }) { model.renameScene(scene.id, to: $0) } }
        }
        .confirm("「\(deleting?.name ?? "")」を消しますか", isPresented: isPresented($deleting), note: "貼り付けたものも一緒に消えます。", yes: "消す") {
            if let deleting { model.deleteScene(deleting.id) }
        }
    }

    @ViewBuilder
    private func menu(_ scene: LiveScene) -> some View {
        Button("編集", systemImage: "pencil") { model.edit(scene) }
        Button("名前を変える", systemImage: "character.cursor.ibeam") { naming = scene }
        Button("複製", systemImage: "doc.on.doc") { model.duplicateScene(scene) }
        if model.isOn(.playlist) { Button("オープニングにする", systemImage: "forward.end") { model.open(.opening(scene.id)) } }
        Button("消す", systemImage: "trash", role: .destructive) { deleting = scene }.disabled(model.scenes.scenes.count <= 1)
    }
}

/// 選んだものがあるあいだ出し、閉じたら空にする。
func isPresented<Value: Sendable>(_ item: Binding<Value?>) -> Binding<Bool> {
    Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
}

private struct SceneCard<Items: View>: View {
    let scene: LiveScene
    @ViewBuilder let items: Items

    @Environment(AppModel.self) private var model

    var body: some View {
        let active = scene.id == model.scenes.activeSceneId
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if scene.orientation == model.scenes.active?.orientation { model.selectScene(scene.id) } else { model.say("配信の向きを変えると使えます") }
            } label: { SceneCanvas(scene: scene).padding(5).overlay { if active { Rectangle().strokeBorder(Paint.text, lineWidth: Space.selected) } } }
                .buttonStyle(PressStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(scene.name)
                .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
            HStack(spacing: 4) {
                if active { LineIcon(.check, size: 18, label: "使っています") }
                Text(scene.name).textStyle(.row).lineLimit(2)
            }
            .padding(.leading, 5)
            .padding(.top, 6)
            HStack(alignment: .top, spacing: 0) {
                Text(note).textStyle(.small).foregroundStyle(Paint.text2).lineLimit(4).padding(.top, 2).frame(maxWidth: .infinity, alignment: .leading)
                Menu { items } label: { LineIcon(.more).frame(width: Space.touch, height: Space.touch).contentShape(.rect) }
                    .foregroundStyle(Paint.text)
                    .accessibilityLabel("\(scene.name)の操作")
            }
            .padding(.leading, 5)
        }
    }

    private var note: String {
        if let opening = model.scenes.opening, opening.sceneId == scene.id { return "始まりに\(durationText(ms: opening.durationMs))" }
        return scene.contents
    }
}

/// 新しい場面の始め方を、映る見本で選ぶ。
private struct NewScenePanel: View {
    let orientation: Orientation
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @TextScale private var scale
    @State private var start = SceneStart.camera
    @State private var name = ""
    @State private var making = false

    var body: some View {
        // 1枚の絵は縦に描いてある。横に使うと左右が空く。
        let starts = SceneStart.allCases.filter { !$0.hasPicture || orientation == .portrait }
        BottomPanel(title: "場面を足す", onClose: onClose) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: scale > 1.3 ? 2 : 3), spacing: 12) {
                ForEach(starts, id: \.self) { choice($0) }
            }
            TextField("名前", text: $name, prompt: hint(start.title)).field().padding(.top, 6)
                .onChange(of: name) {
                    let kept = oneLine(name, maxSceneName)
                    if kept != name { name = kept }
                }
            PrimaryButton(title: "この場面を作る", action: make).disabled(making)
        }
    }

    private func choice(_ choice: SceneStart) -> some View {
        let on = choice == start
        return Button { start = choice } label: {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear
                    .aspectRatio(orientation == .portrait ? 0.8 : 16 / 9, contentMode: .fit)
                    // 絵の場面は、絵の下の側を出す。
                    .overlay(alignment: choice.picture == nil ? .top : .bottom) {
                        if let art = choice.picture { ArtImage(art, mode: .fill) } else { SceneCanvas(scene: sample(choice)).scaledToFill() }
                    }
                    .clipped()
                    .padding(5)
                    .overlay { if on { Rectangle().strokeBorder(Paint.text, lineWidth: Space.selected) } }
                HStack(spacing: 4) {
                    if on { LineIcon(.check, size: 18) }
                    Text(choice.title).textStyle(.row)
                }
                .padding(.leading, 5)
                .padding(.top, 2)
                Words(choice.note, .small).foregroundStyle(Paint.text2).padding(.leading, 5)
            }
            .multilineTextAlignment(.leading)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(choice.title)。\(choice.note)")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func sample(_ start: SceneStart) -> LiveScene { start.scene(name: "", orientation, pip: model.canShowBothCameras) }

    private func make() {
        making = true
        Task {
            defer { making = false }
            var picture: String?
            if let art = start.picture {
                picture = await model.placeArt(art)?.id
                guard picture != nil else { return }
            }
            let typed = name.trimmingCharacters(in: .whitespaces)
            onClose()
            model.addScene(start.scene(name: typed.isEmpty ? start.title : typed, orientation, pictureId: picture, pip: model.canShowBothCameras))
        }
    }
}

extension SceneStart {
    var picture: Art? {
        switch self {
        case .camera, .walk, .talk: nil
        case .rest: .sceneRest
        case .soon: .sceneStart
        case .move: .sceneMove
        }
    }
}

extension AppModel {
    /// もう1つのカメラの小窓を置けるか。
    var canShowBothCameras: Bool { isOn(.dualCamera) && capabilities.frontAndBackTogether }

    /// アプリに入っている絵を、場面に貼れるように素材へ写す。場面は素材の置き場の絵しか映せない。同じ絵は1度だけ写す。
    func placeArt(_ art: Art) async -> Asset? {
        guard let name = art.label else { return nil }
        if let kept = assets.first(where: { $0.kind == .image && $0.name == name }) { return kept }
        guard let file = Bundle.main.url(forResource: art.rawValue, withExtension: "webp"), let data = await Pictures.read(file),
              let picture = await Pictures.importable(data, maxSide: AssetLibrary.maxImageSide)
        else {
            say("絵を取り出せませんでした")
            return nil
        }
        return await addAsset(data: picture.data, name: name, kind: .image, fileExtension: picture.fileExtension)
    }
}

/// 名前を付ける窓。
struct NamePanel: View {
    let title: String
    let initial: String
    let most: Int
    let onClose: () -> Void
    let onDone: (String) -> Void

    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        BottomPanel(title: title, onClose: onClose) {
            TextField("名前", text: $name, prompt: hint("名前")).field().focused($focused)
                .onChange(of: name) {
                    let kept = oneLine(name, most)
                    if kept != name { name = kept }
                }
            PrimaryButton(title: "決める") {
                onClose()
                onDone(trimmed)
            }
            .disabled(trimmed.isEmpty)
        }
        .onAppear {
            name = initial
            focused = true
        }
    }
}
