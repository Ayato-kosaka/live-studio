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
                        LayerSketch(layer: layer, shortSide: min(width, height), view: view)
                            .frame(width: CGFloat(frame.width) * width, height: CGFloat(frame.height) * height, alignment: .topLeading)
                            // 全面のものは、外へ広げると枠が切れて見えなくなる。
                            .markFrame(layer.id == selectedId, out: frame == .full ? 0 : 4)
                            .rotationEffect(.degrees(Double(frame.rotationDeg)))
                            .opacity(layer.visible ? Double(layer.opacity) : 0.3)
                            .position(x: CGFloat(frame.x + frame.width / 2) * width, y: CGFloat(frame.y + frame.height / 2) * height)
                    }
                }
            }
        }
        .aspectRatio(scene.orientation == .portrait ? 9 / 16 : 16 / 9, contentMode: .fit)
        .clipped()
        .onVideo()
    }

    /// 場面ごとに決まった景色。並べたときに、どれも同じ絵に見えないようにする。
    private var view: Art { [Art.viewBeach, .viewTram, .viewPath][scene.id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF } % 3] }
}

private struct LayerSketch: View {
    let layer: Layer
    let shortSide: CGFloat
    let view: Art

    var body: some View {
        switch layer {
        // どのカメラの映像が入る所かが分かればよいので、後ろは景色、前は人の形で代える。
        case .camera(let camera): if camera.facing == .front { SelfSketch() } else { Color.clear.overlay { ArtImage(view, mode: .fill) }.clipped() }
        case .cameraPip(let pip):
            let shape = RoundedCorners(ratio: CGFloat(pip.cornerRadius))
            SelfSketch().clipShape(shape).overlay { shape.stroke(Paint.white, lineWidth: 1) }
        case .image(let image): AssetImage(id: image.assetId, pixels: 720).scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .text(let text): SketchText(text: text.text, style: text.style, shortSide: shortSide)
        case .clock(let clock): SketchText(text: clockPreview(clock), style: clock.style, shortSide: shortSide)
        case .pinnedComment(let pinned): SketchText(text: pinned.showAuthor ? "名前\n固定したコメント" : "固定したコメント", style: pinned.style, shortSide: shortSide)
        case .alert(let alert):
            SketchText(text: "投げ銭の通知", style: alert.style, shortSide: shortSide)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay { RoundedRectangle.button.stroke(Paint.yellow.opacity(0.4)) }
        case .comments(let comments): SketchText(text: comments.showAuthor ? "名前  コメント" : "コメント", style: comments.style, shortSide: shortSide)
        case .captions(let captions): SketchText(text: "話した言葉", style: captions.style, shortSide: shortSide)
        case .drawing(let drawing): StrokesView(strokes: drawing.strokes, shortSide: shortSide)
        case .qr(let qr): QrView(qr: qr)
        case .widget, .feed, .playlist:
            LineIcon(layer.icon, size: shortSide * 0.12)
                .foregroundStyle(Paint.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Paint.text.opacity(0.2), in: .button)
                .overlay { RoundedRectangle.button.stroke(Paint.text.opacity(0.6)) }
        }
    }
}

/// 前のカメラの代わり。
private struct SelfSketch: View {
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [Color(hex: 0xC9D4CC), Color(hex: 0x8FA39B)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)
            ))
            let unit = min(size.width, size.height * 0.75)
            let (x, y) = (size.width / 2, size.height * 0.46)
            func oval(_ left: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
                context.fill(Path(ellipseIn: CGRect(x: left, y: top, width: unit * width, height: unit * height)), with: .color(color))
            }
            oval(x - unit * 0.42, size.height - unit * 0.42, 0.84, 0.9, StudioTokens.ink)
            context.fill(Path(CGRect(x: x - unit * 0.08, y: y, width: unit * 0.16, height: max(size.height - unit * 0.36 - y, 0))), with: .color(Color(hex: 0xE9C7A8)))
            oval(x - unit * 0.225, y - unit * 0.33, 0.45, 0.52, Color(hex: 0x2B2A2A))
            oval(x - unit * 0.17, y - unit * 0.2, 0.34, 0.42, Color(hex: 0xF1D3B6))
        }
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

struct QrView: View {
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
