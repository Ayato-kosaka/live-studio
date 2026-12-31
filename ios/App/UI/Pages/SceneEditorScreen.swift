import LiveApp
import LiveCore
import SwiftUI

/// 場面の編集（F-06）。「保存」するまで配信には出ない。
struct SceneEditorScreen: View {
    @Environment(AppModel.self) private var model
    @State private var leaving = false
    @State private var pen = DrawingPen()

    var body: some View {
        if let draft = model.draft {
            VStack(spacing: 0) {
                header(draft)
                GeometryReader { space in
                    let sideways = space.size.width > space.size.height
                    let layout = sideways ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                    layout {
                        EditorCanvas(scene: draft.scene, selectedId: draft.selectedId, pen: draft.drawing ? pen : nil)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Paint.ink)
                        controls(draft)
                    }
                }
            }
            .background(Paint.panel.ignoresSafeArea())
            .onPanel()
            .toolbar(.hidden, for: .navigationBar)
            // 左端から引いて戻ると、確かめずに変更が消えてしまう。
            .navigationBarBackButtonHidden()
            .confirm("変更を捨てますか", isPresented: $leaving, yes: "捨てる", no: "編集を続ける") { model.closeEditor() }
        }
    }

    private func header(_ draft: SceneDraft) -> some View {
        HStack(spacing: 0) {
            PageIcon(icon: .close, label: "編集をやめる") { if draft.isChanged { leaving = true } else { model.closeEditor() } }
            Text(draft.scene.name).textStyle(.heading).lineLimit(1).padding(.leading, 2).frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
            PageIcon(icon: .undo, label: "元に戻す") { model.draft?.undo() }.disabled(!draft.canUndo)
            PrimaryButton(title: "保存") { model.saveDraft() }.fixedSize().disabled(!draft.isChanged).padding(.horizontal, 8)
        }
        .padding(.vertical, 4)
        .groove()
    }

    private func controls(_ draft: SceneDraft) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: draft.selected == nil && !draft.drawing ? 0 : 14) {
                    if draft.drawing, let drawing = draft.scene.drawing {
                        PenControls(
                            pen: $pen, hasStrokes: !drawing.strokes.isEmpty,
                            undo: { edit(drawing) { _ = $0.popLast() } }, clear: { edit(drawing) { $0 = [] } }, done: { model.draft?.drawing = false }
                        )
                    } else if let selected = draft.selected {
                        LayerControls(layer: selected) { model.draft?.drawing = true }
                    } else {
                        LayerList(scene: draft.scene)
                    }
                }
                .padding(.horizontal, Space.edge)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollCue()
            if !draft.drawing { actions(draft) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Paint.panel)
    }

    /// 次にすることを、いつも下に置く。
    private func actions(_ draft: SceneDraft) -> some View {
        HStack(spacing: Space.button) {
            if let selected = draft.selected {
                if case .camera = selected {} else {
                    SecondaryButton(title: "外す", icon: .delete) { model.draft?.change { $0.removingLayer(selected.id) } }
                }
                PrimaryButton(title: "ここに置く") { model.draft?.select(nil) }
            } else {
                PrimaryButton(title: "画面に足す", icon: .add) { model.open(.parts) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Space.edge)
        .padding(.vertical, 10)
    }

    private func edit(_ drawing: Layer.Drawing, _ change: @escaping (inout [Stroke]) -> Void) {
        model.draft?.change { try $0.updatingLayer(drawing.id) { layer in
            guard case .drawing(var drawing) = layer else { return }
            change(&drawing.strokes)
            layer = .drawing(drawing)
        } }
    }
}

/// 触って選び、そのまま動かす。2本の指で大きさと傾きを変える。小さいものは、どこを触っても選んだものが動く。
private struct EditorCanvas: View {
    let scene: LiveScene
    let selectedId: String?
    /// 描いているあいだは、ほかの貼り付けは指で動かない。
    let pen: DrawingPen?

    @Environment(AppModel.self) private var model
    /// OS が操作を取り上げたときも、false に戻る。
    @GestureState private var moving = false
    @State private var before = Reading()
    @State private var line: [Float] = []

    /// 指の操作の、前に読んだ値。変わった分だけを当てる。
    private struct Reading {
        var started = false
        var travel = CGSize.zero
        var scale: CGFloat = 1
        var angle = Angle.zero
    }

    var body: some View {
        SceneCanvas(scene: scene, selectedId: selectedId)
            .overlay {
                if let pen {
                    GeometryReader { space in
                        StrokePath(points: line)
                            .stroke(Color(argb: pen.color), style: StrokeStyle(
                                lineWidth: CGFloat(pen.width) * min(space.size.width, space.size.height), lineCap: .round, lineJoin: .round
                            ))
                            .contentShape(.rect)
                            .gesture(draw(pen, in: space.size))
                    }
                } else {
                    GeometryReader { space in
                        Color.clear
                            .contentShape(.rect)
                            .gesture(move(space.size))
                            .onTapGesture { at in model.draft?.select(hit(at, space.size)) }
                    }
                }
            }
            .clipShape(.button)
            .onChange(of: moving) { if !moving { finish() } }
            .accessibilityElement()
            .accessibilityLabel(scene.layer(selectedId ?? "").map { "場面の見取り図。\($0.label) を選んでいます" } ?? "場面の見取り図")
    }

    private func hit(_ at: CGPoint, _ size: CGSize) -> String? {
        guard size.width > 0, size.height > 0 else { return nil }
        return scene.layerId(atX: Float(at.x / size.width), y: Float(at.y / size.height), aspect: Float(size.width / size.height))
    }

    private func move(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .simultaneously(with: MagnifyGesture().simultaneously(with: RotateGesture()))
            .updating($moving) { _, moving, _ in moving = true }
            .onChanged { value in
                if !before.started {
                    before.started = true
                    if model.draft?.selectedId == nil, let start = value.first?.startLocation { model.draft?.select(hit(start, size)) }
                }
                let travel = value.first?.translation ?? before.travel
                let scale = value.second?.first?.magnification ?? before.scale
                let angle = value.second?.second?.rotation ?? before.angle
                let (dx, dy) = (Float((travel.width - before.travel.width) / size.width), Float((travel.height - before.travel.height) / size.height))
                let (zoom, turn) = (Float(scale / max(before.scale, 0.01)), Float(angle.degrees - before.angle.degrees))
                (before.travel, before.scale, before.angle) = (travel, scale, angle)
                guard let target = model.draft?.selected, !target.locked else { return }
                model.draft?.change(group: "gesture") {
                    $0.movingLayer(target.id, dx: dx, dy: dy).scalingLayer(target.id, by: zoom).rotatingLayer(target.id, by: turn)
                }
            }
    }

    private func finish() {
        before = Reading()
        guard let target = model.draft?.selected, !target.locked else { return }
        model.draft?.change(group: "gesture") { try $0.updatingLayer(target.id) { $0.frame = $0.frame.snapped } }
        model.draft?.endGroup()
    }

    private func draw(_ pen: DrawingPen, in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let x = Float(value.location.x / size.width), y = Float(value.location.y / size.height)
                if line.count >= 2, abs(line[line.count - 2] - x) + abs(line[line.count - 1] - y) < 0.004 { return }
                line += [x, y]
            }
            .onEnded { _ in
                let stroke = Stroke(points: line, color: pen.color, width: pen.width)
                line = []
                guard !stroke.points.isEmpty else { return }
                let added = model.draft?.change { try $0.drawing(stroke) } ?? true
                if !added { model.say(AppModel.tooManyStrokes) }
            }
    }
}

/// 何も選んでいないとき。重なりの順（手前が上）。
private struct LayerList: View {
    let scene: LiveScene

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("重なりと場所").textStyle(.heading).accessibilityAddTraits(.isHeader)
            Words("上にある物ほど、手前に映ります。押すと直せます。", .note).foregroundStyle(Paint.text2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 8)
        ForEach(scene.layers.reversed(), id: \.id) { row($0) }
    }

    private func row(_ layer: Layer) -> some View {
        let name = model.name(of: layer)
        return HStack(spacing: 0) {
            Button { model.draft?.select(layer.id) } label: {
                HStack(spacing: 12) {
                    picture(layer).frame(width: 40, height: 40).background(Paint.ink).clipped()
                    Text(name).textStyle(.row).foregroundStyle(layer.visible ? Paint.text : .text2).lineLimit(2).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if layer.locked { LineIcon(.lock, size: 18, label: "動かないようにしています").foregroundStyle(Paint.text2) }
                }
                .frame(minHeight: Space.row)
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("選ぶ")
            PageIcon(icon: layer.visible ? .eye : .eyeOff, label: layer.visible ? "\(name)を隠す" : "\(name)を出す") {
                model.draft?.change { try $0.settingVisible(layer.id, !layer.visible) }
            }
        }
        .groove()
    }

    /// 映る物が絵なら、その絵を出す。
    @ViewBuilder
    private func picture(_ layer: Layer) -> some View {
        switch layer {
        case .image(let image): AssetImage(id: image.assetId, pixels: 200).scaledToFit()
        case .camera(let camera): SceneCanvas(scene: LiveScene(id: scene.id, name: "", layers: [.camera(Layer.Camera(id: "sample", facing: camera.facing))])).scaledToFill()
        default: LineIcon(layer.icon, size: 24).foregroundStyle(Paint.white)
        }
    }
}

extension AppModel {
    /// 一覧に出す名前。画像は、取り込んだときの名前で見分ける。
    func name(of layer: Layer) -> String {
        guard case .image(let image) = layer, let asset = assets.first(where: { $0.id == image.assetId }) else { return layer.label }
        return asset.displayName
    }
}

extension Optional {
    func asyncMap<Result>(_ transform: (Wrapped) async -> Result?) async -> Result? {
        guard let value = self else { return nil }
        return await transform(value)
    }
}
