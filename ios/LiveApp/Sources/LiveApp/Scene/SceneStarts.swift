import LiveCore

/// 新しい場面の始め方。絵の場面は、開いてすぐ使える。
public enum SceneStart: String, CaseIterable, Sendable {
    case camera, walk, talk, rest, soon, move

    public var title: String {
        switch self {
        case .camera: "カメラだけ"
        case .walk: "歩く"
        case .talk: "話す"
        case .rest: "休む"
        case .soon: "まもなく"
        case .move: "移動中"
        }
    }

    public var note: String {
        switch self {
        case .camera: "あとから足せます"
        case .walk: "小窓と時計つき"
        case .talk: "前のカメラを大きく"
        case .rest: "声だけ届きます"
        case .soon: "始まるまでの1枚"
        case .move: "乗り物のあいだ"
        }
    }

    private var words: String? {
        switch self {
        case .camera, .walk, .talk: nil
        case .rest: "ひと休み"
        case .soon: "まもなく\n始まります"
        case .move: "移動中です"
        }
    }

    /// 全面の絵を使う場面。
    public var hasPicture: Bool { words != nil }

    /// `pictureId` は、`hasPicture` の場面で敷く素材。
    public func scene(name: String, _ orientation: Orientation, pictureId: String? = nil, pip: Bool = true) -> Scene {
        let empty = Scene(id: newId(), name: String(name.prefix(maxSceneName)), orientation: orientation)
        switch self {
        case .camera: return empty
        case .walk:
            let inset = pip ? (try? empty.withPip(true)) ?? empty : empty
            return (try? inset.addingLayer(NewLayers.clock(orientation))) ?? inset
        case .talk: return empty.flippedCamera()
        case .rest, .soon, .move:
            let text = Layer.text(Layer.Text(
                id: newId(), frame: Frame(x: 0.06, y: 0.1, width: 0.88, height: 0.2), text: words ?? "",
                style: TextStyle(size: 0.11, color: self == .soon ? "#FFFFFFFF" : "#FF111111", align: .center, outlineColor: nil)
            ))
            let ground = pictureId.map { Layer.image(Layer.Image(id: newId(), frame: .full, locked: true, assetId: $0)) }
            return ([ground, text].compactMap(\.self)).reduce(empty) { scene, layer in (try? scene.addingLayer(layer)) ?? scene }
        }
    }
}

extension Scene {
    /// 何が映る場面か。名前だけでは、開くまで分からない。
    public var contents: String {
        let shown = layers.filter(\.visible)
        let base: String? = if shown.contains(where: \.isWholePicture) {
            "1枚の絵"
        } else if let camera, camera.visible {
            camera.facing == .front ? "前のカメラ" : "後ろのカメラ"
        } else {
            nil
        }
        var rest: [String] = []
        for layer in shown where !layer.isWholePicture {
            let name: String
            switch layer {
            case .camera: continue
            case .cameraPip: name = "小窓"
            case .text: name = "文字"
            default: name = layer.label
            }
            if !rest.contains(name) { rest.append(name) }
        }
        let more = rest.prefix(2).joined(separator: "・") + (rest.count > 2 ? "ほか" : "")
        return [base, more.isEmpty ? nil : more].compactMap(\.self).joined(separator: "と")
    }

    /// 画面のふちに付ける枠の絵を替える。枠は1枚だけで、指で動かないように固定し、いちばん手前に置く。`frames` は、枠として取り込んだ素材。
    public func framed(with assetId: String?, frames: Set<String>) throws -> Scene {
        var scene = self
        for layer in layers where layer.isWholePicture { if case .image(let image) = layer, frames.contains(image.assetId) { scene = scene.removingLayer(layer.id) } }
        guard let assetId else { return scene }
        return try scene.addingLayer(.image(Layer.Image(id: newId(), frame: .full, locked: true, assetId: assetId)))
    }
}

extension Layer {
    /// 全面に敷いた絵。
    public var isWholePicture: Bool { if case .image(let image) = self { image.frame == .full } else { false } }
}
