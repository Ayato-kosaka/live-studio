import Foundation
import LiveCore

// 画面から使う場面の操作のうち、LiveCore の編集に無いもの。どれも元の値を変えず、新しい値を返す。

public func newId() -> String { String(UUID().uuidString.lowercased().prefix(8)) }

public let maxSceneName = 20

extension Scene {
    public var camera: Layer.Camera? { first { if case .camera(let layer) = $0 { layer } else { nil } } }
    public var pip: Layer.CameraPip? { first { if case .cameraPip(let layer) = $0 { layer } else { nil } } }
    public var alert: Layer.Alert? { first { if case .alert(let layer) = $0 { layer } else { nil } } }
    public var pinnedComment: Layer.PinnedComment? { first { if case .pinnedComment(let layer) = $0 { layer } else { nil } } }
    public var comments: Layer.Comments? { first { if case .comments(let layer) = $0 { layer } else { nil } } }
    public var captions: Layer.Captions? { first { if case .captions(let layer) = $0 { layer } else { nil } } }
    public var playlist: Layer.Playlist? { first { if case .playlist(let layer) = $0 { layer } else { nil } } }
    public var drawing: Layer.Drawing? { first { if case .drawing(let layer) = $0 { layer } else { nil } } }

    /// `source` の映像を出しているか。
    public func shows(_ source: FeedSource) -> Bool {
        layers.contains { if case .feed(let feed) = $0 { feed.visible && feed.source == source } else { false } }
    }

    func first<Found>(_ pick: (Layer) -> Found?) -> Found? { layers.lazy.compactMap(pick).first }

    /// カメラの前後を決める。
    public func facing(_ facing: CameraFacing) -> Scene {
        changing(camera?.id) { layer in
            guard case .camera(var camera) = layer else { return }
            camera.facing = facing
            layer = .camera(camera)
        }
    }

    public func mirroringCamera(_ on: Bool) -> Scene {
        changing(camera?.id) { layer in
            guard case .camera(var camera) = layer else { return }
            camera.mirrored = on
            layer = .camera(camera)
        }
    }

    public func flippedCamera() -> Scene { facing(camera?.facing == .front ? .back : .front) }

    /// 前後同時の小窓を付け外しする。
    public func withPip(_ on: Bool) throws -> Scene {
        switch (on, pip) {
        case (true, nil): try addingLayer(.cameraPip(Layer.CameraPip(id: newId(), frame: NewLayers.pipFrame(orientation))))
        case (true, let pip?): try settingVisible(pip.id, true)
        case (false, let pip?): removingLayer(pip.id)
        case (false, nil): self
        }
    }

    /// 字幕の置き場所を出し入れする。消さずに隠すので、置いた場所と字の見た目が残る。
    public func withCaptions(_ on: Bool) throws -> Scene {
        if let captions { return try settingVisible(captions.id, on) }
        return on ? try addingLayer(NewLayers.captions(orientation)) : self
    }

    /// 固定したコメントの置き場所を足す。隠してあれば出す。
    public func withPinnedComment() throws -> Scene {
        if let hidden = pinnedComment { return try settingVisible(hidden.id, true) }
        return try addingLayer(NewLayers.pinnedComment(orientation))
    }

    /// 線を1本足す。描く場所が無ければ作る。上限を超えるなら投げる（描いたものを、断りなく消さない）。
    /// `stroke` の点は、映像の全体に対する割合。
    public func drawing(_ stroke: Stroke) throws -> Scene {
        let sheet = drawing
        let frame = sheet?.frame ?? .full
        let placed = Stroke(points: stroke.points.enumerated().map { index, value in
            index % 2 == 0 ? (value - frame.x) / frame.width : (value - frame.y) / frame.height
        }, color: stroke.color, width: stroke.width)
        let strokes = (sheet?.strokes ?? []) + [placed]
        guard strokes.count <= SceneCodec.maxStrokes, strokes.reduce(0, { $0 + $1.points.count / 2 }) <= SceneCodec.maxStrokePoints else { throw TooManyStrokes() }
        guard var sheet else {
            guard case .drawing(var layer) = NewLayers.drawing() else { return self }
            layer.strokes = strokes
            return try addingLayer(.drawing(layer))
        }
        sheet.strokes = strokes
        sheet.visible = true
        return try updatingLayer(sheet.id) { [sheet] in $0 = .drawing(sheet) }
    }

    /// 値の範囲を破らない変更だけに使う。破ったら元のまま返す（指の操作の途中で落とさないため）。
    public func changing(_ id: String?, _ change: (inout Layer) -> Void) -> Scene {
        guard let id else { return self }
        return (try? updatingLayer(id, change)) ?? self
    }
}

struct TooManyStrokes: Error {}

extension Scene {
    /// (`x`, `y`) にあるいちばん手前のもの。固定したカメラ・お絵描き・画面いっぱいの絵は選ばない。`aspect` は幅÷高さ。
    public func layerId(atX x: Float, y: Float, aspect: Float) -> String? {
        // 細いものでも指で触れるように、最小の幅を持たせる。
        let touch: Float = 0.03
        return layers.last { layer in
            guard layer.visible else { return false }
            if layer.locked {
                switch layer {
                case .camera, .drawing: return false
                default: if layer.isWholePicture { return false }
                }
            }
            let frame = layer.frame
            // 傾きは画面の上の長さで戻す（割合のままだと縦横で縮尺が違う）。
            let dx = (x - (frame.x + frame.width / 2)) * aspect
            let dy = y - (frame.y + frame.height / 2)
            let angle = -frame.rotationDeg * .pi / 180
            let across = dx * cos(angle) - dy * sin(angle)
            let down = dx * sin(angle) + dy * cos(angle)
            return abs(across) <= max(frame.width * aspect / 2, touch) && abs(down) <= max(frame.height / 2, touch)
        }?.id
    }
}

extension Layer {
    public var style: TextStyle? {
        get {
            switch self {
            case .text(let layer): layer.style
            case .clock(let layer): layer.style
            case .pinnedComment(let layer): layer.style
            case .alert(let layer): layer.style
            case .comments(let layer): layer.style
            case .captions(let layer): layer.style
            default: nil
            }
        }
        set {
            guard let newValue else { return }
            switch self {
            case .text(var layer): layer.style = newValue; self = .text(layer)
            case .clock(var layer): layer.style = newValue; self = .clock(layer)
            case .pinnedComment(var layer): layer.style = newValue; self = .pinnedComment(layer)
            case .alert(var layer): layer.style = newValue; self = .alert(layer)
            case .comments(var layer): layer.style = newValue; self = .comments(layer)
            case .captions(var layer): layer.style = newValue; self = .captions(layer)
            default: break
            }
        }
    }

    /// 一覧に出す名前。
    public var label: String {
        switch self {
        case .camera: "カメラ"
        case .cameraPip: "もう1つのカメラ"
        case .image: "画像"
        case .text(let layer): layer.text.allSatisfy(\.isWhitespace) ? "文字" : layer.text.replacingOccurrences(of: "\n", with: " ")
        case .clock: "時計"
        case .pinnedComment: "固定したコメント"
        case .alert: "投げ銭の通知"
        case .widget: "ウィジェット"
        case .feed(let layer): layer.source == .externalCamera ? "外部カメラ" : "この端末の画面"
        case .playlist: "動画・曲"
        case .qr: "QRコード"
        case .comments: "コメント"
        case .captions: "字幕"
        case .drawing: "お絵描き"
        }
    }
}

/// 映像の端から離して置く幅。
private let edge: Float = 0.04

extension Frame {
    /// 9か所のどれかに置く。`column`・`row` は 0・1・2（左・中・右、上・中・下）。
    public func placed(column: Int, row: Int) -> Frame {
        var frame = self
        frame.x = [edge, 0.5 - width / 2, 1 - width - edge][column]
        frame.y = [edge, 0.5 - height / 2, 1 - height - edge][row]
        return frame
    }

    /// まっすぐ（0・90・180・270度）の近くに来たら吸い付ける。
    public var snapped: Frame {
        let nearest = (rotationDeg / 90).rounded() * 90
        guard abs(rotationDeg - nearest) < 4 else { return self }
        var frame = self
        frame.rotationDeg = nearest.truncatingRemainder(dividingBy: 360)
        return frame
    }
}

extension SceneCollection {
    public func withScene(_ scene: Scene) -> SceneCollection {
        var next = self
        if let index = scenes.firstIndex(where: { $0.id == scene.id }) { next.scenes[index] = scene } else { next.scenes.append(scene) }
        return next
    }

    /// いまの場面を変える。
    public func changingActive(_ change: (Scene) throws -> Scene) rethrows -> SceneCollection {
        guard let active else { return self }
        return withScene(try change(active))
    }

    /// `orientation` の場面を使う状態にする。無ければカメラだけの場面を作る。
    public func active(for orientation: Orientation) -> SceneCollection {
        if active?.orientation == orientation { return self }
        var next = self
        if let found = scenes.first(where: { $0.orientation == orientation }) {
            next.activeSceneId = found.id
            return next
        }
        let created = Scene(
            id: newId(), name: orientation == .portrait ? "縦の場面" : "横の場面", orientation: orientation,
            layers: [.camera(Layer.Camera(id: "camera", facing: active?.camera?.facing ?? .back))]
        )
        next.scenes.append(created)
        next.activeSceneId = created.id
        return next
    }
}

/// 新しく置くときの場所。人の顔と、YouTube の画面に重なる端を避ける。
public enum NewLayers {
    static func pipFrame(_ orientation: Orientation) -> Frame {
        // どちらも画面の上では縦横 3:4 に見える。
        orientation == .portrait
            ? Frame(x: 0.66, y: 0.09, width: 0.3, height: 0.225) : Frame(x: 0.8, y: 0.05, width: 0.17, height: 0.4)
    }

    public static func text(_ text: String) -> Layer {
        .text(Layer.Text(id: newId(), frame: Frame(x: 0.08, y: 0.14, width: 0.84, height: 0.1), text: text))
    }

    public static func clock(_ orientation: Orientation) -> Layer {
        .clock(Layer.Clock(id: newId(), frame: orientation == .portrait
            ? Frame(x: 0.06, y: 0.06, width: 0.3, height: 0.06) : Frame(x: 0.03, y: 0.05, width: 0.16, height: 0.1)))
    }

    public static func pinnedComment(_ orientation: Orientation) -> Layer {
        .pinnedComment(Layer.PinnedComment(id: newId(), frame: orientation == .portrait
            ? Frame(x: 0.06, y: 0.6, width: 0.88, height: 0.14) : Frame(x: 0.04, y: 0.7, width: 0.56, height: 0.2)))
    }

    public static func alert(_ orientation: Orientation) -> Layer {
        .alert(Layer.Alert(id: newId(), frame: orientation == .portrait
            ? Frame(x: 0.1, y: 0.24, width: 0.8, height: 0.2) : Frame(x: 0.28, y: 0.12, width: 0.44, height: 0.36)))
    }

    /// 既定のページの縦横比（800×600）に合わせる。
    public static func widget(_ url: String, _ orientation: Orientation) -> Layer {
        .widget(Layer.Widget(id: newId(), frame: orientation == .portrait
            ? Frame(x: 0.15, y: 0.2, width: 0.7, height: 0.295) : Frame(x: 0.34, y: 0.1, width: 0.32, height: 0.427), url: url))
    }

    /// `ratio` は画像の幅÷高さ。
    public static func image(_ assetId: String, ratio: Float, _ orientation: Orientation) -> Layer {
        .image(Layer.Image(id: newId(), frame: centered(ratio: ratio, width: 0.5, maxHeight: 0.4, orientation), assetId: assetId))
    }

    public static func playlist(_ assetIds: [String], _ orientation: Orientation) -> Layer {
        .playlist(Layer.Playlist(
            id: newId(), frame: centered(ratio: 16 / 9, width: orientation == .portrait ? 0.9 : 0.5, maxHeight: 0.5, orientation),
            assetIds: assetIds
        ))
    }

    /// 読み取りやすいように、正方形で右下に置く。
    public static func qr(_ content: String, _ orientation: Orientation) -> Layer {
        var frame = centered(ratio: 1, width: orientation == .portrait ? 0.32 : 0.18, maxHeight: 0.4, orientation)
        frame.x = 1 - frame.width - 0.04
        frame.y = orientation == .portrait ? 0.52 : 1 - frame.height - 0.07
        return .qr(Layer.Qr(id: newId(), frame: frame, content: content))
    }

    public static func comments(_ orientation: Orientation) -> Layer {
        .comments(Layer.Comments(id: newId(), frame: orientation == .portrait
            ? Frame(x: 0.04, y: 0.5, width: 0.7, height: 0.3) : Frame(x: 0.03, y: 0.42, width: 0.34, height: 0.5)))
    }

    public static func captions(_ orientation: Orientation) -> Layer {
        .captions(Layer.Captions(id: newId(), frame: orientation == .portrait
            ? Frame(x: 0.06, y: 0.74, width: 0.88, height: 0.09) : Frame(x: 0.2, y: 0.82, width: 0.6, height: 0.13)))
    }

    public static func feed(_ source: FeedSource, _ orientation: Orientation) -> Layer {
        .feed(Layer.Feed(
            id: newId(), frame: centered(ratio: 16 / 9, width: orientation == .portrait ? 0.6 : 0.34, maxHeight: 0.4, orientation),
            source: source
        ))
    }

    public static func drawing() -> Layer { .drawing(Layer.Drawing(id: newId())) }

    private static func centered(ratio: Float, width: Float, maxHeight: Float, _ orientation: Orientation) -> Frame {
        let screen: Float = orientation == .portrait ? 9 / 16 : 16 / 9
        let ratio = ratio.isFinite && ratio > 0 ? min(max(ratio, 0.05), 20) : 1
        var width = width
        var height = width * screen / ratio
        if height > maxHeight {
            width *= maxHeight / height
            height = maxHeight
        }
        return Frame(x: 0.5 - width / 2, y: 0.5 - height / 2, width: width, height: height)
    }
}
