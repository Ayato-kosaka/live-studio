import LiveApp
import LiveCore
import SwiftUI

/// もう1つのカメラの小窓（F-04）を、映像の上で直接動かす。軽く押すと、大きい映像と入れ替わる。
/// 準備の画面では引いて動かす。配信中は、ポケットや握り直しで動かないように、0.5秒押し続けてから動かす。
struct InsetOver: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear.allowsHitTesting(false).onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { VideoPlace.shared.frame = $0 }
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
                .overlay { if held != nil { Color.clear.markFrame() } }
                .frame(width: CGFloat(frame.width) * size.width, height: CGFloat(frame.height) * size.height)
                .onTapGesture { model.flipCamera() }
                .gesture(live ? nil : move(size))
                .gesture(live ? holdThenMove(size) : nil)
                .accessibilityElement()
                .accessibilityLabel(scene.camera?.facing == .front ? "後ろのカメラの小窓" : "前のカメラの小窓")
                .accessibilityHint("大きい映像と入れ替える")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.flipCamera() }
                .accessibilityActions {
                    Button("左上へ") { place { $0.pipCornered(left: true, top: true, $1) } }
                    Button("右上へ") { place { $0.pipCornered(left: false, top: true, $1) } }
                    Button("左下へ") { place { $0.pipCornered(left: true, top: false, $1) } }
                    Button("右下へ") { place { $0.pipCornered(left: false, top: false, $1) } }
                    Button("大きく") { place { $0.pipSized($0.width + 0.1, $1) } }
                    Button("小さく") { place { $0.pipSized($0.width - 0.1, $1) } }
                }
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
        place { _, orientation in held.now.pipSnapped(orientation) }
    }

    private func place(_ change: @escaping @Sendable (Frame, LiveCore.Orientation) -> Frame) {
        let orientation = scene.orientation
        model.changePip {
            var pip = $0
            pip.frame = change(pip.frame, orientation)
            return pip
        }
    }
}

/// 小窓の入切と、形・大きさ。
struct InsetSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let together = model.capabilities.frontAndBackTogether
        let scene = model.scenes.active
        SwitchRow(
            title: "もう1つのカメラを小窓で映す", note: together ? nil : "この端末では使えません。左上の「前後」で入れ替えられます",
            isOn: together && scene?.pip?.visible == true
        ) { on in model.changeScenes { try $0.changingActive { try $0.withPip(on) } } }
            .disabled(!together)
        if together, let scene, let pip = scene.pip, pip.visible { InsetSettings(pip: pip, orientation: scene.orientation) }
    }
}

/// 小窓の形と大きさ。
struct InsetSettings: View {
    let pip: Layer.CameraPip
    let orientation: LiveCore.Orientation

    @Environment(AppModel.self) private var model
    @State private var width: Float?

    var body: some View {
        let first = (firstPipWidth(orientation) * 100).rounded(), now = (width ?? pip.frame.width) * 100
        Group {
            HStack(spacing: 0) {
                ForEach(PipShape.allCases, id: \.self) { shape in
                    ShapeTile(shape: shape, selected: shape == pip.shape(orientation)) {
                        let orientation = orientation
                        model.changePip { $0.shaped(shape, orientation) }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            ValueDial(
                label: "小窓の大きさ", value: now, scale: DialScale(range: pipWidth.lowerBound * 100...pipWidth.upperBound * 100, step: 1, major: 5),
                text: { "\(Int($0.rounded()))%" }, tickText: { "\(Int($0.rounded()))" }, resetText: "\(Int(first))に戻す",
                onReset: now.rounded() == first ? nil : { resize(first / 100) }
            ) { next in
                width = next / 100
                model.showPip(pip.frame.pipSized(next / 100, orientation))
            } onEnd: {
                if let width { resize(width) }
            }
            SwitchRow(title: "小窓の左右を返す", isOn: pip.mirrored) { on in
                model.changePip {
                    var pip = $0
                    pip.mirrored = on
                    return pip
                }
            }
            if let notice = insetNotice(model.status) { Note(text: notice.text) }
            Note(text: "映像の小窓を引くと動き、押すと大きい映像と入れ替わります。配信中は、長く押してから引きます。")
        }
        .disabled(pip.locked)
    }

    private func resize(_ to: Float) {
        let orientation = orientation
        model.changePip {
            var pip = $0
            pip.frame = pip.frame.pipSized(to, orientation)
            return pip
        }
        width = nil
    }
}

private struct ShapeTile: View {
    let shape: PipShape
    let selected: Bool
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let ink = selected ? Paint.buttonText : isEnabled ? .text : .text2
        let ratio = CGFloat(shape.ratio)
        Tile(label: shape.label, selected: selected, action: action) {
            Group { if shape == .round { Ellipse().strokeBorder(ink, lineWidth: 2) } else { Rectangle().strokeBorder(ink, lineWidth: 2) } }
                .frame(width: min(26, 26 * ratio), height: min(26, 26 / ratio))
                .frame(width: 26, height: 26)
        }
    }
}

/// 見本の付いた選択肢の1つ。すき間なく並べる。
struct Tile<Sample: View>: View {
    let label: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let sample: Sample

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                sample
                Text(label).textStyle(.label).lineLimit(1).minimumScaleFactor(0.7).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            .foregroundStyle(selected ? Paint.buttonText : isEnabled ? .text : .text2)
            .padding(.horizontal, 2)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 68, maxHeight: .infinity)
            .background(selected ? Paint.button : .sunk)
            .overlay(alignment: .top) { if selected { SelectedMark() } }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
