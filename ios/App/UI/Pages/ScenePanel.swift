import LiveApp
import LiveCore
import LiveMediaCore
import LiveStream
import SwiftUI

/// 場面の切り替え。配信中も1回で替わる。
struct ScenePanel: View {
    let onClose: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        let scenes = model.scenes
        BottomPanel(title: "場面", onClose: onClose) {
            FlowLayout {
                ForEach(scenes.scenes.filter { $0.orientation == scenes.active?.orientation }, id: \.id) { scene in
                    ChoiceChip(title: scene.name, selected: scene.id == scenes.activeSceneId) { model.selectScene(scene.id) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.isOn(.dualCamera) {
                let together = model.capabilities.frontAndBackTogether
                SwitchRow(
                    title: "もう1つのカメラを小窓で映す", note: together ? nil : "この端末では使えません。「前後」で前と後ろを入れ替えられます",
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
}
