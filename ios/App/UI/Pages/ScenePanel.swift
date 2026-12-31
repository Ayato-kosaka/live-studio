import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 場面の切り替え。配信中も1回で替わる。
struct ScenePanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model
    @TextScale private var scale

    var body: some View {
        let scenes = model.scenes
        BottomPanel(title: "場面", onClose: onClose) {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(scenes.scenes.filter { $0.orientation == scenes.active?.orientation }, id: \.id) { choice($0) }
                }
            }
            .scrollIndicators(.hidden)
            if model.isOn(.dualCamera) {
                let together = model.capabilities.frontAndBackTogether
                SwitchRow(
                    title: "もう1つのカメラを小窓で映す", note: together ? nil : "この端末では使えません。「切替」で前と後ろを入れ替えられます",
                    isOn: together && scenes.active?.pip?.visible == true
                ) { on in model.changeScenes { try $0.changingActive { try $0.withPip(on) } } }
                    .disabled(!together)
                if together, let scene = scenes.active, let pip = scene.pip, pip.visible { InsetSettings(pip: pip, orientation: scene.orientation) }
            }
            HStack(spacing: 10) {
                SecondaryButton(title: "編集", icon: .edit) {
                    onClose()
                    if let scene = scenes.active { model.edit(scene) }
                }
                SecondaryButton(title: "一覧", icon: .scene) {
                    onClose()
                    model.open(.scenes)
                }
            }
        }
    }

    private func choice(_ scene: LiveScene) -> some View {
        let on = scene.id == model.scenes.activeSceneId
        return Button { model.selectScene(scene.id) } label: {
            VStack(spacing: 2) {
                SceneCanvas(scene: scene).padding(5).overlay { if on { Rectangle().strokeBorder(Paint.text, lineWidth: Space.selected) } }
                Text(scene.name).textStyle(.label).lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(width: (scene.orientation == .portrait ? 78 : 136) * min(max(scale, 1), 1.5))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(scene.name)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}
