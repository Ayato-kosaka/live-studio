import LiveApp
import LiveCore
import SwiftUI

/// もう1つのカメラの小窓（F-04）を、映像の上で直接動かす。軽く押すと、大きい映像と入れ替わる。
/// 準備の画面では引いて動かす。配信中は、ポケットや握り直しで動かないように、0.5秒押し続けてから動かす。
struct InsetOver: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isOn(.dualCamera), model.capabilities.frontAndBackTogether, !model.status.camera.off, !model.status.opening,
           let scene = model.scenes.active, let pip = scene.pip, pip.visible, !pip.locked {
            InsetHandle(pip: pip, scene: scene, live: model.status.isOnAir)
        }
    }
}

private struct InsetHandle: View {
    let pip: Layer.CameraPip
    let scene: LiveScene
    let live: Bool

    @Environment(AppModel.self) private var model
    /// OS が操作を取り上げたときも、false に戻る。
    @GestureState private var touching = false
    /// 動かし始めたときの場所と、いまの場所。
    @State private var held: (from: Frame, now: Frame)?

    var body: some View {
        GeometryReader { space in
            let size = space.size
            let frame = held?.now ?? pip.frame
            Color.clear
                .contentShape(.rect)
                .overlay { if held != nil { RoundedRectangle(cornerRadius: 12).stroke(Palette.accent, lineWidth: 2) } }
                .frame(width: CGFloat(frame.width) * size.width, height: CGFloat(frame.height) * size.height)
                .onTapGesture { model.flipCamera() }
                .gesture(live ? nil : move(size))
                .gesture(live ? holdThenMove(size) : nil)
                .accessibilityElement()
                .accessibilityLabel(scene.camera?.facing == .front ? "後ろのカメラの小窓" : "前のカメラの小窓")
                .accessibilityHint("大きい映像と入れ替える")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.flipCamera() }
                .accessibilityIdentifier("inset")
                .position(x: CGFloat(frame.x + frame.width / 2) * size.width, y: CGFloat(frame.y + frame.height / 2) * size.height)
        }
        .coordinateSpace(.named(Self.stage))
        .onChange(of: touching) { if !touching { finish() } }
    }

    private static let stage = "stage"

    private typealias Move = SimultaneousGesture<DragGesture, MagnifyGesture>

    /// 1本で動かし、2本で大きさを変える。
    private func move(_ size: CGSize) -> some Gesture {
        // 受け皿そのものが動くので、動かない映像の側で測る。
        DragGesture(minimumDistance: 8, coordinateSpace: .named(Self.stage)).simultaneously(with: MagnifyGesture())
            .updating($touching) { _, touching, _ in touching = true }
            .onChanged { follow($0, size) }
    }

    private func holdThenMove(_ size: CGSize) -> some Gesture {
        LongPressGesture(minimumDuration: 0.5)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.stage)).simultaneously(with: MagnifyGesture()))
            .updating($touching) { value, touching, _ in if case .second(true, _) = value { touching = true } }
            .onChanged { value in
                guard case .second(true, let moved) = value else { return }
                // 押し続けたら、動かす前に枠を出して知らせる。
                if held == nil { held = (pip.frame, pip.frame) }
                if let moved { follow(moved, size) }
            }
    }

    private func follow(_ value: Move.Value, _ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let from = held?.from ?? pip.frame
        let travel = value.first?.translation ?? .zero
        let scale = Float(value.second?.magnification ?? 1)
        let next = from.pipSized(from.width * scale, scene.orientation)
            .pipMoved(Float(travel.width / size.width), Float(travel.height / size.height))
        held = (from, next)
        model.showPip(next)
    }

    private func finish() {
        guard let held else { return }
        self.held = nil
        let frame = held.now.pipSnapped(scene.orientation)
        model.changePip {
            var pip = $0
            pip.frame = frame
            return pip
        }
    }
}

/// 小窓の形と大きさ。
struct InsetSettings: View {
    let pip: Layer.CameraPip
    let orientation: LiveCore.Orientation

    @Environment(AppModel.self) private var model
    @State private var width: Float?

    var body: some View {
        Group {
            Choice(options: PipShape.allCases, selected: pip.shape(orientation), label: \.label) { shape in
                let orientation = orientation
                model.changePip { $0.shaped(shape, orientation) }
            }
            LabeledSlider(label: "小窓の大きさ", value: width ?? pip.frame.width, range: pipWidth) { next in
                width = next
                model.showPip(pip.frame.pipSized(next, orientation))
            } onEnd: {
                guard let width else { return }
                let orientation = orientation
                model.changePip {
                    var pip = $0
                    pip.frame = pip.frame.pipSized(width, orientation)
                    return pip
                }
                self.width = nil
            }
            if let notice = insetNotice(model.status) { Note(text: notice.text) }
            Note(text: "映像の小窓を引くと動き、押すと大きい映像と入れ替わります。配信中は、長く押してから引きます。")
        }
        .disabled(pip.locked)
    }
}
