import LiveCore
import LiveMediaCore
import Synchronization

/// いま映している場面と、重ねるコメント。
public struct PictureInput: Equatable, Sendable {
    public var scene: Scene?
    public var comments: [ChatEvent]

    public init(scene: Scene? = nil, comments: [ChatEvent] = []) {
        self.scene = scene
        self.comments = comments
    }
}

/// 描いてほしい絵1枚。前と同じ値なら、描き直さない。
public struct PictureRequest: Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case qr(content: String, color: String, backgroundColor: String)
        case comments([CommentLine], style: TextStyle)
        case strokes([Stroke])
    }

    public let layerId: String
    /// 絵の大きさ（画素）。
    public let width: Int
    public let height: Int
    /// 字の大きさ・線の太さの元になる、画面の短辺（画素）。
    public let shortSide: Int
    public let content: Content

    public init(layerId: String, width: Int, height: Int, shortSide: Int, content: Content) {
        self.layerId = layerId
        self.width = width
        self.height = height
        self.shortSide = shortSide
        self.content = content
    }
}

/// 映像に重ねるコメント1行。
public struct CommentLine: Equatable, Sendable {
    /// 名前を出さない設定なら nil。
    public let author: String?
    public let headline: String?
    public let text: String
    public let isSupport: Bool
}

/// 絵の描き手。アプリでは CoreGraphics と CoreImage。
public protocol PicturePainter: Sendable {
    /// 描けなければ nil。
    func paint(_ request: PictureRequest) -> LayerPicture?
}

/// QR・重ねるコメント・お絵描きを描いて、映像に渡す。中身が変わったときだけ描く（置いていなければ何もしない）。
public final class PictureBoard: Sendable {
    /// 絵を作る基準の短辺。画質が下がっても、映像の側が縮めて使う（描き直しで熱を増やさない）。
    static let shortSide = 1_080

    private let engine: any LiveEngine
    private let painter: any PicturePainter
    private let shown = Mutex<[String: PictureRequest]>([:])

    public init(engine: any LiveEngine, painter: any PicturePainter) {
        self.engine = engine
        self.painter = painter
    }

    /// 取り消すまで続ける。描いているあいだに何度変わっても、次に描くのは最後の1回だけ。
    public func run(_ input: StateValue<PictureInput>) async {
        for await input in input.values() { show(input) }
    }

    func show(_ input: PictureInput) {
        let wanted = Self.requests(input)
        let placed = Set(input.scene?.layers.map(\.id) ?? [])
        // 場面から消えた貼り付けの絵は、映像の側が捨てている。同じ ID で戻ってきたら、また渡す。
        let before = shown.withLock { shown in
            shown = shown.filter { placed.contains($0.key) }
            return shown
        }
        for request in wanted where before[request.layerId] != request {
            // 描けなければ、前の絵を残さない。
            engine.setPicture(painter.paint(request), forLayer: request.layerId)
            shown.withLock { $0[request.layerId] = request }
        }
        for id in before.keys where !wanted.contains(where: { $0.layerId == id }) && placed.contains(id) {
            engine.setPicture(nil, forLayer: id)
            shown.withLock { $0[id] = nil }
        }
    }

    static func requests(_ input: PictureInput) -> [PictureRequest] {
        guard let scene = input.scene else { return [] }
        return scene.layers.compactMap { layer in
            guard layer.visible else { return nil }
            let content: PictureRequest.Content
            switch layer {
            case .qr(let qr): content = .qr(content: qr.content, color: qr.color, backgroundColor: qr.backgroundColor)
            case .drawing(let drawing) where !drawing.strokes.isEmpty: content = .strokes(drawing.strokes)
            case .comments(let comments) where !input.comments.isEmpty:
                content = .comments(input.comments.map { CommentLine($0, showAuthor: comments.showAuthor) }, style: comments.style)
            default: return nil
            }
            let portrait = scene.orientation == .portrait
            let (screenWidth, screenHeight) = portrait ? (shortSide, shortSide * 16 / 9) : (shortSide * 16 / 9, shortSide)
            // 画面からはみ出す大きさでも、絵は画面の大きさまで。
            return PictureRequest(
                layerId: layer.id,
                width: min(max(Int((layer.frame.width * Float(screenWidth)).rounded()), 2), screenWidth),
                height: min(max(Int((layer.frame.height * Float(screenHeight)).rounded()), 2), screenHeight),
                shortSide: shortSide, content: content
            )
        }
    }
}

extension CommentLine {
    init(_ event: ChatEvent, showAuthor: Bool) {
        author = showAuthor ? event.author?.displayName : nil
        headline = event.headline
        text = event.body
        isSupport = event.isSupport
    }
}
