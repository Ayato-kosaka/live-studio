import LiveApp
import LiveCore
import SwiftUI

/// 場面の見取り図。一覧と編集で同じものを使う。実際の配信の絵は映像の側が描く。
struct SceneCanvas: View {
    let scene: LiveScene
    var selectedId: String?

    var body: some View {
        GeometryReader { space in
            let (width, height) = (space.size.width, space.size.height)
            ZStack(alignment: .topLeading) {
                Color(hex: 0x05070A)
                ForEach(scene.layers, id: \.id) { layer in
                    // 隠してあるものも、選んでいるあいだは薄く出す。
                    if layer.visible || layer.id == selectedId {
                        let frame = layer.frame
                        LayerSketch(layer: layer, shortSide: min(width, height))
                            .frame(width: CGFloat(frame.width) * width, height: CGFloat(frame.height) * height, alignment: .topLeading)
                            .overlay { if layer.id == selectedId { Rectangle().stroke(Palette.accent, lineWidth: 2) } }
                            .rotationEffect(.degrees(Double(frame.rotationDeg)))
                            .opacity(layer.visible ? Double(layer.opacity) : 0.3)
                            .position(x: CGFloat(frame.x + frame.width / 2) * width, y: CGFloat(frame.y + frame.height / 2) * height)
                    }
                }
            }
        }
        .aspectRatio(scene.orientation == .portrait ? 9 / 16 : 16 / 9, contentMode: .fit)
        .clipped()
    }
}

private struct LayerSketch: View {
    let layer: Layer
    let shortSide: CGFloat

    var body: some View {
        switch layer {
        case .camera: camera(0x3A4C5A, 0x1B262E, "video.fill", 0.16)
        case .cameraPip(let pip):
            camera(0x7B8D99, 0x46555F, "person.fill", 0.12)
                .clipShape(RoundedCorners(ratio: CGFloat(pip.cornerRadius)))
        case .image(let image): AssetImage(id: image.assetId, pixels: 720).scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .text(let text): SketchText(text: text.text, style: text.style, shortSide: shortSide)
        case .clock(let clock): SketchText(text: clockPreview(clock), style: clock.style, shortSide: shortSide)
        case .pinnedComment(let pinned): SketchText(text: pinned.showAuthor ? "名前\n固定したコメント" : "固定したコメント", style: pinned.style, shortSide: shortSide)
        case .alert(let alert):
            SketchText(text: "投げ銭の通知", style: alert.style, shortSide: shortSide)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(Palette.warning.opacity(0.4)) }
        case .comments(let comments): SketchText(text: comments.showAuthor ? "名前  コメント" : "コメント", style: comments.style, shortSide: shortSide)
        case .captions(let captions): SketchText(text: "話した言葉", style: captions.style, shortSide: shortSide)
        case .drawing(let drawing): StrokesView(strokes: drawing.strokes, shortSide: shortSide)
        case .qr(let qr): QrView(qr: qr)
        case .widget, .feed, .playlist:
            Image(systemName: layer.symbol)
                .font(.system(size: shortSide * 0.12))
                .foregroundStyle(Palette.accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.accent.opacity(0.2), in: .rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(Palette.accent.opacity(0.6)) }
        }
    }

    private func camera(_ top: UInt32, _ bottom: UInt32, _ icon: String, _ size: CGFloat) -> some View {
        LinearGradient(colors: [Color(hex: top), Color(hex: bottom)], startPoint: .top, endPoint: .bottom)
            .overlay { Image(systemName: icon).font(.system(size: shortSide * size)).foregroundStyle(.white.opacity(0.4)) }
    }
}

/// 角の丸み。`ratio` は 0 で四角、1 で短辺の半分。
struct RoundedCorners: Shape {
    let ratio: CGFloat

    func path(in rect: CGRect) -> Path { Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2 * ratio) }
}

/// 描いた線の全部。
struct StrokesView: View {
    let strokes: [Stroke]
    /// 線の太さの元になる、画面の短辺。
    let shortSide: CGFloat

    var body: some View {
        ZStack {
            ForEach(Array(strokes.enumerated()), id: \.offset) { _, stroke in
                StrokePath(points: stroke.points).stroke(
                    Color(argb: stroke.color), style: StrokeStyle(lineWidth: CGFloat(stroke.width) * shortSide, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }
}

private struct QrView: View {
    let qr: Layer.Qr

    @State private var picture: CGImage?

    var body: some View {
        Group {
            if let picture { Image(decorative: picture, scale: 1).resizable().interpolation(.none).scaledToFit() } else { Color.clear }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: qr.content + qr.color + qr.backgroundColor) {
            picture = QrPicture.make(content: qr.content, color: qr.color, background: qr.backgroundColor)
        }
    }
}

private struct SketchText: View {
    let text: String
    let style: TextStyle
    let shortSide: CGFloat

    private var side: (text: TextAlignment, box: Alignment) {
        switch style.align {
        case .left: (.leading, .leading)
        case .center: (.center, .center)
        case .right: (.trailing, .trailing)
        }
    }

    var body: some View {
        let size = shortSide * CGFloat(style.size)
        let edge = style.outlineColor.map { Color(argb: $0) } ?? .clear
        let width = size * 0.05
        Text(text)
            // 配信の絵と同じ大きさで見せるので、端末の文字の大きさには合わせない。
            .font(.system(size: size, weight: style.bold ? .bold : .regular))
            .foregroundStyle(Color(argb: style.color))
            .shadow(color: edge, radius: 0, x: width, y: width)
            .shadow(color: edge, radius: 0, x: -width, y: -width)
            .multilineTextAlignment(side.text)
            .frame(maxWidth: .infinity, alignment: side.box)
            .background(style.backgroundColor.map { Color(argb: $0) } ?? .clear)
    }
}

/// 取り込んだ画像を、使う大きさまで縮めて出す。
struct AssetImage: View {
    let id: String
    /// 長い辺の画素。
    let pixels: Int

    @Environment(AppModel.self) private var model
    @State private var picture: CGImage?

    var body: some View {
        Group {
            if let picture { Image(decorative: picture, scale: 1).resizable() } else { Color.clear }
        }
        .task(id: id) {
            guard let file = model.services.assets.resolve(id) else { return picture = nil }
            picture = await Pictures.small(file, pixels: pixels)
        }
    }
}
