import LiveApp
import LiveCore
import SwiftUI

/// 編集中の場面に足せる物（F-06）。押す前に、映るとおりの見本で選べるようにする。
struct PartsScreen: View {
    @Environment(AppModel.self) private var model
    @TextScale private var scale
    @State private var picking: Picking?
    @State private var entering: Entering?

    private struct Picking: Identifiable {
        let kinds: [AssetKind]
        var id: String { kinds.map(\.rawValue).joined() }
    }

    private enum Entering: String, Identifiable {
        case widget, qr
        var id: String { rawValue }
    }

    var body: some View {
        if let scene = model.draft?.scene {
            let columns = [GridItem(.adaptive(minimum: 108 * min(max(scale, 1), 1.5)), spacing: 0)]
            ScrollView {
                LazyVGrid(columns: columns, spacing: 0) { parts(scene) }
                if !model.remote.materials.isEmpty {
                    Text("配布の素材").textStyle(.row).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.edge).padding(.top, 22).padding(.bottom, 6)
                        .accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: columns, spacing: 0) {
                        ForEach(model.remote.materials) { material in
                            part(material.name) { icon(.spark) } action: { Task { if let asset = await model.addMaterial(material) { place(asset) } } }
                        }
                    }
                }
            }
            .scrollCue()
            .panel(item: $picking, dim: true) { AssetPicker(kinds: $0.kinds, onPick: place) }
            .panel(item: $entering, dim: true) { what in
                switch what {
                case .widget: WidgetPanel { model.addPart(NewLayers.widget($0, scene.orientation)) }
                case .qr: QrPanel(initial: "") { model.addPart(NewLayers.qr($0, scene.orientation)) }
                }
            }
            .navigationTitle("画面に足す")
            .navigationBarTitleDisplayMode(.inline)
            // 見本の色を映像の上と合わせるために、この面だけ墨にする。
            .background { Paint.ink.ignoresSafeArea() }
            .toolbarBackground(StudioTokens.ink, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .onVideo()
        }
    }

    @ViewBuilder
    private func parts(_ scene: LiveScene) -> some View {
        let side = scene.orientation
        let chat = model.canSignIn || model.canReadPublicChat
        part("文字") { TagSample(text: "いま、港町") } action: { model.addPart(NewLayers.text("文字")) }
        part("時計") {
            TimelineView(.everyMinute) { Text(clockPreview(Layer.Clock(id: "sample", frame: .full), at: $0.date)).font(.custom(TextFont.extraBold, fixedSize: 26)) }
        } action: { model.addPart(NewLayers.clock(side)) }
        if model.canShowBothCameras, scene.pip == nil {
            part("もう1つのカメラ") { SceneCanvas(scene: SceneStart.camera.scene(name: "", side).withInset).frame(height: side == .portrait ? 78 : 50) } action: {
                model.draft?.change { try $0.withPip(true) }
                model.draft?.select(model.draft?.scene.pip?.id)
                model.backToEditor()
            }
        }
        if chat, scene.alert == nil { part("投げ銭の通知") { ArtImage(.gift5) } action: { model.addPart(NewLayers.alert(side)) } }
        if chat, model.isOn(.commentOverlay), scene.comments == nil { part("流れるコメント") { CommentsSample() } action: { model.addPart(NewLayers.comments(side)) } }
        if chat, scene.pinnedComment == nil { part("固定コメント") { TagSample(text: "あと何分？", art: .tagArrow) } action: { model.addPart(NewLayers.pinnedComment(side)) } }
        if model.isOn(.captions), model.capabilities.captions, scene.captions == nil {
            part("字幕") { Plate(text: "この角を曲がると\n川が見えます", ground: StudioTokens.white, ink: StudioTokens.slab, size: 11) } action: {
                Task { if await Permissions.requestSpeech() { model.addPart(NewLayers.captions(side)) } else { model.say("端末の設定で、音声認識を許可してください") } }
            }
        }
        part("シール") { ArtImage(.stickerSun) } action: { model.open(.stickers) }
        // 枠の絵は縦の配信の形に描いてある。
        if side == .portrait { part("枠") { FrameSample(art: .frameTown) } action: { model.open(.frames) } }
        part("画像") { ArtImage(.photo) } action: { picking = Picking(kinds: [.image, .animation]) }
        if model.isOn(.playlist), scene.playlist == nil { part("動画・曲") { PlaySample() } action: { picking = Picking(kinds: [.video, .audio]) } }
        if model.isOn(.drawing) { part("お絵描き") { ScribbleSample() } action: { draw(scene) } }
        if model.isOn(.qr) { part("QRコード") { QrView(qr: Layer.Qr(id: "sample", frame: .full, content: "https://www.youtube.com/")).frame(width: 72, height: 72) } action: { entering = .qr } }
        if model.isOn(.widget) {
            part("ウィジェット") { icon(.web) } action: {
                let count = scene.layers.count { if case .widget = $0 { true } else { false } }
                if count >= SceneCodec.maxWidgets { model.say("ウィジェットは\(SceneCodec.maxWidgets)枚までです") } else { entering = .widget }
            }
        }
        if model.isOn(.externalCamera), !has(.externalCamera, scene) { part("外部カメラ") { icon(.signal) } action: { model.addPart(NewLayers.feed(.externalCamera, side)) } }
        if model.isOn(.screenShare), !has(.screen, scene) { part("この端末の画面") { icon(.portrait) } action: { model.addPart(NewLayers.feed(.screen, side)) } }
        if !model.assets.isEmpty { part("素材から") { icon(.library) } action: { picking = Picking(kinds: AssetKind.allCases) } }
    }

    private func part(_ name: String, @ViewBuilder _ sample: () -> some View, action: @escaping () -> Void) -> some View {
        let sample = sample()
        return Button(action: action) {
            VStack(spacing: 8) {
                sample.frame(height: 80).frame(maxWidth: .infinity).accessibilityHidden(true)
                Text(name).textStyle(.row).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .trailing) { Paint.groove.frame(width: Space.hairline) }
            .overlay(alignment: .bottom) { Paint.groove.frame(height: Space.hairline) }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(name)
    }

    private func icon(_ icon: AppIcon) -> some View { LineIcon(icon, size: 44).foregroundStyle(Paint.white) }

    private func has(_ source: FeedSource, _ scene: LiveScene) -> Bool { scene.layers.contains { if case .feed(let feed) = $0 { feed.source == source } else { false } } }

    private func draw(_ scene: LiveScene) {
        if scene.drawing == nil, model.draft?.add(NewLayers.drawing()) == false { return model.say("これ以上は置けません") }
        model.draft?.drawing = true
        model.backToEditor()
    }

    private func place(_ asset: Asset) {
        switch asset.kind {
        case .image, .animation: Task { await model.addPicture(asset) }
        case .video, .audio:
            guard model.isOn(.playlist) else { return model.say("いまは使えません") }
            guard let scene = model.draft?.scene, let playlist = scene.playlist else { return model.addPart(NewLayers.playlist([asset.id], model.draft?.scene.orientation ?? .portrait)) }
            guard playlist.assetIds.count < SceneCodec.maxPlaylistItems else { return model.say("これ以上は足せません") }
            model.draft?.change { try $0.updatingLayer(playlist.id) { layer in
                guard case .playlist(var playlist) = layer else { return }
                playlist.assetIds.append(asset.id)
                layer = .playlist(playlist)
            } }
            model.draft?.select(playlist.id)
            model.backToEditor()
        }
    }
}

extension AppModel {
    /// 足したら見取り図に戻り、足した物を選んだまま、その場で直せるようにする。
    fileprivate func addPart(_ layer: Layer) { if draft?.add(layer) == false { say("これ以上は置けません") } else { backToEditor() } }

    fileprivate func addPicture(_ asset: Asset) async {
        let ratio = await services.assets.resolve(asset.id).asyncMap(Pictures.ratio) ?? 1
        guard let side = draft?.scene.orientation else { return }
        addPart(NewLayers.image(asset.id, ratio: ratio, side))
    }
}

extension LiveScene {
    fileprivate var withInset: LiveScene { (try? withPip(true)) ?? self }
}

// MARK: 見本

/// 札の上の字。見本の絵からはみ出さないように、端末の字の大きさには合わせない。
private struct TagSample: View {
    let text: String
    var art = Art.tagTorn

    var body: some View {
        ArtImage(art).overlay { Text(text).font(.custom(TextFont.bold, fixedSize: 13)).foregroundStyle(StudioTokens.ink).lineLimit(1) }
    }
}

private struct Plate: View {
    let text: String
    let ground: Color
    let ink: Color
    let size: CGFloat

    var body: some View {
        Text(text).font(.custom(TextFont.medium, fixedSize: size)).lineSpacing(3).multilineTextAlignment(.center).foregroundStyle(ink)
            .fixedSize().padding(.horizontal, 7).padding(.vertical, 3).background(ground)
    }
}

private struct CommentsSample: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(["花がきれい", "足もと気をつけて", "おはよう"], id: \.self) { Plate(text: $0, ground: Color(hex: 0x39434A), ink: StudioTokens.white, size: 10) }
        }
    }
}

private struct PlaySample: View {
    var body: some View {
        ArtImage(.viewCanal, mode: .fill).frame(width: 92, height: 58).clipped()
            .overlay {
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(StudioTokens.ink))
                    context.fill(Path { path in
                        path.addLines([CGPoint(x: 0.36, y: 0.26), CGPoint(x: 0.74, y: 0.5), CGPoint(x: 0.36, y: 0.74)].map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) })
                        path.closeSubpath()
                    }, with: .color(StudioTokens.white))
                }
                .frame(width: 28, height: 28)
            }
    }
}

private struct ScribbleSample: View {
    var body: some View {
        Canvas { context, size in
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * size.width, y: y * size.height) }
            let path = Path { path in
                path.move(to: at(0.04, 0.75))
                path.addCurve(to: at(0.36, 0.6), control1: at(0.2, -0.2), control2: at(0.36, 0.1))
                path.addCurve(to: at(0.92, 0.3), control1: at(0.4, 1.25), control2: at(0.62, 0.6))
                path.move(to: at(0.7, 0.2))
                path.addLine(to: at(0.93, 0.28))
                path.addLine(to: at(0.85, 0.62))
            }
            context.stroke(path, with: .color(StudioTokens.yellow), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 84, height: 50)
    }
}

/// 枠の見本。中の景色まで見せないと、どこが透けるのか分からない。
private struct FrameSample: View {
    let art: Art?

    var body: some View {
        Color.clear.aspectRatio(9 / 16, contentMode: .fit)
            .overlay { ArtImage(.viewCanal, mode: .fill) }
            .overlay { if let art, let image = art.image { Image(uiImage: image).resizable() } }
            .clipped()
            .accessibilityHidden(true)
    }
}

// MARK: シールと枠

struct StickersScreen: View {
    @Environment(AppModel.self) private var model

    private static let all: [Art] = [.stickerSun, .stickerRain, .stickerShoe, .stickerArrow, .stickerPoint, .stickerBubble]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Words("置いてから、2本の指で大きさと傾きを変えられます。", .note).foregroundStyle(Paint.text2)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                    ForEach(Self.all, id: \.self) { art in
                        Button { Task { if let asset = await model.placeArt(art) { await model.addPicture(asset) } } } label: {
                            Color.clear.aspectRatio(1.25, contentMode: .fit).overlay { ArtImage(art).padding(18) }.background(Paint.sunk).contentShape(.rect)
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityLabel(art.label ?? "")
                    }
                }
            }
            .padding(Space.edge)
        }
        .scrollCue()
        .page("シール")
    }
}

/// 画面のふちに付ける枠。
struct FramesScreen: View {
    @Environment(AppModel.self) private var model
    @State private var picked: Art?

    private static let all: [Art] = [.framePaper, .frameInk, .frameTown]

    /// 枠として写した素材。
    private var placed: [String: Art] {
        var placed: [String: Art] = [:]
        for asset in model.assets where asset.kind == .image { if let art = Self.all.first(where: { $0.label == asset.name }) { placed[asset.id] = art } }
        return placed
    }

    var body: some View {
        if let scene = model.draft?.scene {
            ScrollPage(title: "枠") {
                PageNote("いちばん手前に付きます。視聴者には、枠の全部が見えます。").padding(.vertical, 8)
                // 選んだ枠を、いまの場面の上で大きく見せる。
                SceneCanvas(scene: bare(scene))
                    .overlay { if let image = picked?.image { Image(uiImage: image).resizable() } }
                    .frame(height: 300)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Paint.ink)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("この場面に付けたところ。\(picked?.label ?? "枠なし")")
                HStack(alignment: .top, spacing: 8) { ForEach([nil] + Self.all, id: \.self) { choice($0) } }
                    .padding(.horizontal, Space.edge)
                    .padding(.vertical, 14)
            }
            .footer { PrimaryButton(title: picked == nil ? "枠を付けない" : "この枠を付ける") { put(picked) } }
            .onAppear {
                let placed = placed
                picked = scene.layers.lazy.compactMap { if case .image(let image) = $0, $0.isWholePicture { placed[image.assetId] } else { nil } }.first
            }
        }
    }

    private func bare(_ scene: LiveScene) -> LiveScene { (try? scene.framed(with: nil, frames: Set(placed.keys))) ?? scene }

    private func choice(_ art: Art?) -> some View {
        let on = art == picked
        return Button { picked = art } label: {
            VStack(spacing: 4) {
                FrameSample(art: art).padding(5).overlay { if on { Rectangle().strokeBorder(Paint.text, lineWidth: Space.selected) } }
                Text(art?.label?.replacingOccurrences(of: "の枠", with: "") ?? "なし").textStyle(.row)
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(art?.label ?? "枠なし")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func put(_ art: Art?) {
        Task {
            var asset: Asset?
            if let art {
                asset = await model.placeArt(art)
                guard asset != nil else { return }
            }
            let (id, frames) = (asset?.id, Set(placed.keys))
            if model.draft?.change({ try $0.framed(with: id, frames: frames) }) == false { model.say("これ以上は置けません") } else { model.backToEditor() }
        }
    }
}
