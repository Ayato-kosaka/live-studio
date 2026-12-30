import LiveApp
import LiveCore
import SwiftUI

/// 場面の編集（F-06）。「保存」するまで配信には出ない。
struct SceneEditorScreen: View {
    @Environment(AppModel.self) private var model
    @State private var leaving = false
    @State private var pen: DrawingPen?

    var body: some View {
        if let draft = model.draft {
            VStack(spacing: 0) {
                header(draft)
                GeometryReader { space in
                    let sideways = space.size.width > space.size.height
                    let layout = sideways ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                    layout {
                        EditorCanvas(scene: draft.scene, selectedId: draft.selectedId, pen: pen)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        ScrollView { VStack(spacing: 14) { controls(draft) }.padding(.horizontal, 20).padding(.vertical, 16) }
                            .scrollDismissesKeyboard(.interactively)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Palette.surface, in: .rect(topLeadingRadius: 24, topTrailingRadius: 24))
                    }
                }
            }
            .background(Palette.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            // 左端から引いて戻ると、確かめずに変更が消えてしまう。
            .navigationBarBackButtonHidden()
            .alert("変更を捨てますか", isPresented: $leaving) {
                Button("捨てる", role: .destructive) { model.closeEditor() }
                Button("編集を続ける", role: .cancel) {}
            }
        }
    }

    private func header(_ draft: SceneDraft) -> some View {
        HStack(spacing: 4) {
            Button { if draft.isChanged { leaving = true } else { model.closeEditor() } } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                .accessibilityLabel("編集をやめる")
            Text(draft.scene.name).font(.headline).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Button { model.draft?.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44) }
                .disabled(!draft.canUndo)
                .accessibilityLabel("元に戻す")
            Button("保存") { model.saveDraft() }.font(.headline).frame(minWidth: 60, minHeight: 44).disabled(!draft.isChanged)
        }
        .foregroundStyle(Palette.text)
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func controls(_ draft: SceneDraft) -> some View {
        if let drawing = draft.scene.drawing, pen != nil {
            PenControls(
                pen: Binding(get: { pen ?? DrawingPen() }, set: { pen = $0 }), hasStrokes: !drawing.strokes.isEmpty,
                undo: { edit(drawing) { _ = $0.popLast() } }, clear: { edit(drawing) { $0 = [] } }, done: { pen = nil }
            )
        } else if let selected = draft.selected {
            LayerControls(layer: selected) { pen = DrawingPen() }
        } else {
            LayerList(scene: draft.scene) { pen = DrawingPen() }
        }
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
            .clipShape(.rect(cornerRadius: 10))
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

/// 何も選んでいないとき。足すものと、重なりの順（手前が上）。
private struct LayerList: View {
    let scene: LiveScene
    let onDraw: () -> Void

    @Environment(AppModel.self) private var model
    @State private var picking: Picking?
    @State private var materials = false
    @State private var entering: Entering?

    private struct Picking: Identifiable {
        let kinds: [AssetKind]
        var id: String { kinds.map(\.rawValue).joined() }
    }

    fileprivate enum Entering: String, Identifiable {
        case widget
        case qr
        var id: String { rawValue }
    }

    var body: some View {
        SectionLabel(title: "足す")
        FlowLayout { addButtons }.frame(maxWidth: .infinity, alignment: .leading)
        if materials {
            FlowLayout {
                ForEach(model.remote.materials) { material in
                    ChoiceChip(title: material.name, selected: false) {
                        materials = false
                        Task { if let asset = await model.addMaterial(material) { place(asset) } }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        SectionLabel(title: "重なり（上が手前）")
        ForEach(scene.layers.reversed(), id: \.id) { row($0) }
            .sheet(item: $picking) { AssetPicker(kinds: $0.kinds, onPick: place) }
            .sheet(item: $entering) { what in
                switch what {
                case .widget: WidgetPanel { add(NewLayers.widget($0, scene.orientation)) }
                case .qr: QrPanel(initial: "") { add(NewLayers.qr($0, scene.orientation)) }
                }
            }
    }

    @ViewBuilder
    private var addButtons: some View {
        button("文字", "textformat") { add(NewLayers.text("文字")) }
        button("画像", "photo") { picking = Picking(kinds: [.image, .animation]) }
        if model.isOn(.playlist), scene.playlist == nil { button("動画・曲", "play.rectangle.on.rectangle") { picking = Picking(kinds: [.video, .audio]) } }
        if !model.assets.isEmpty { button("素材から", "photo.on.rectangle") { picking = Picking(kinds: AssetKind.allCases) } }
        if !model.remote.materials.isEmpty { button("配布の素材", "sparkles") { materials.toggle() } }
        if model.isOn(.qr) { button("QRコード", "qrcode") { entering = .qr } }
        if model.isOn(.drawing) {
            button("お絵描き", "scribble") {
                if scene.drawing == nil { add(NewLayers.drawing()) }
                if model.draft?.scene.drawing != nil { onDraw() }
            }
        }
        button("時計", "clock") { add(NewLayers.clock(scene.orientation)) }
        if model.canSignIn || model.canReadPublicChat {
            if scene.pinnedComment == nil { button("固定コメント", "pin.fill") { add(NewLayers.pinnedComment(scene.orientation)) } }
            if model.isOn(.commentOverlay), scene.comments == nil { button("流れるコメント", "text.bubble") { add(NewLayers.comments(scene.orientation)) } }
            if scene.alert == nil { button("投げ銭の通知", "heart.fill") { add(NewLayers.alert(scene.orientation)) } }
        }
        if model.isOn(.widget) {
            button("ウィジェット", "globe") {
                let count = scene.layers.count { if case .widget = $0 { true } else { false } }
                if count >= SceneCodec.maxWidgets { model.say("ウィジェットは\(SceneCodec.maxWidgets)枚までです") } else { entering = .widget }
            }
        }
        if model.isOn(.captions), model.capabilities.captions, scene.captions == nil {
            button("字幕", "captions.bubble") { Task { if await Permissions.requestSpeech() { add(NewLayers.captions(scene.orientation)) } else { model.say("端末の設定で、音声認識を許可してください") } } }
        }
        if model.isOn(.externalCamera), !has(.externalCamera) { button("外部カメラ", "web.camera") { add(NewLayers.feed(.externalCamera, scene.orientation)) } }
        if model.isOn(.screenShare), !has(.screen) { button("この端末の画面", "iphone") { add(NewLayers.feed(.screen, scene.orientation)) } }
        if model.capabilities.frontAndBackTogether, model.isOn(.dualCamera), scene.pip == nil {
            button("もう1つのカメラ", "pip.fill") { model.draft?.change { try $0.withPip(true) } }
        }
    }

    private func button(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        SecondaryButton(title: title, icon: icon, action: action).fixedSize()
    }

    private func has(_ source: FeedSource) -> Bool { scene.layers.contains { if case .feed(let feed) = $0 { feed.source == source } else { false } } }

    private func add(_ layer: Layer) { if model.draft?.add(layer) == false { model.say("これ以上は置けません") } }

    private func place(_ asset: Asset) {
        switch asset.kind {
        case .image, .animation:
            Task {
                let ratio = await model.services.assets.resolve(asset.id).asyncMap(Pictures.ratio) ?? 1
                add(NewLayers.image(asset.id, ratio: ratio, scene.orientation))
            }
        case .video, .audio:
            guard model.isOn(.playlist) else { return model.say("いまは使えません") }
            guard let playlist = model.draft?.scene.playlist else { return add(NewLayers.playlist([asset.id], scene.orientation)) }
            guard playlist.assetIds.count < SceneCodec.maxPlaylistItems else { return model.say("これ以上は足せません") }
            model.draft?.change { try $0.updatingLayer(playlist.id) { layer in
                guard case .playlist(var playlist) = layer else { return }
                playlist.assetIds.append(asset.id)
                layer = .playlist(playlist)
            } }
            model.draft?.select(playlist.id)
        }
    }

    private func row(_ layer: Layer) -> some View {
        HStack(spacing: 14) {
            Button { model.draft?.select(layer.id) } label: {
                HStack(spacing: 14) {
                    Image(systemName: layer.symbol).foregroundStyle(Palette.textMuted).frame(width: 26).accessibilityHidden(true)
                    Text(layer.label)
                        .foregroundStyle(layer.visible ? Palette.text : Palette.textMuted)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if layer.locked { Image(systemName: "lock.fill").font(.caption).foregroundStyle(Palette.textMuted).accessibilityLabel("動かないようにしています") }
                }
                .frame(minHeight: 48)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("選ぶ")
            Button { model.draft?.change { try $0.settingVisible(layer.id, !layer.visible) } } label: {
                Image(systemName: layer.visible ? "eye" : "eye.slash").frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(layer.visible ? "\(layer.label)を隠す" : "\(layer.label)を出す")
        }
    }
}

extension Optional {
    func asyncMap<Result>(_ transform: (Wrapped) async -> Result?) async -> Result? {
        guard let value = self else { return nil }
        return await transform(value)
    }
}
