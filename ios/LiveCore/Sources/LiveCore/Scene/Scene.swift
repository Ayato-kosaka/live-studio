public enum Orientation: String, Codable, Sendable {
    case portrait = "PORTRAIT"
    case landscape = "LANDSCAPE"
}

public enum CameraFacing: String, Codable, Sendable {
    case back = "BACK"
    case front = "FRONT"
}

/// カメラの代わり・追加に映す、外から届く映像。
public enum FeedSource: String, Codable, Sendable, CaseIterable {
    /// 同じ回線の別の機器が RTMP で送ってくる映像（F-17）。
    case externalCamera = "EXTERNAL_CAMERA"
    /// この端末の画面（F-20）。
    case screen = "SCREEN"
}

/// 文字の動き。`none` なら、変わったときだけ描き直す。
public enum TextMotion: String, Codable, Sendable, CaseIterable {
    case none = "NONE"
    /// 右から左へ流す。
    case scroll = "SCROLL"
    /// ゆっくり明るさを変える。
    case pulse = "PULSE"
    /// 上下に小さく揺らす。
    case bounce = "BOUNCE"
}

/// 配信画面の中の置き場所。画面の幅・高さを 1 とする割合なので、解像度を落としても見た目は変わらない。
/// (`x`, `y`) は左上。はみ出してよい。`rotationDeg` は中心を軸に時計回り。
public struct Frame: Codable, Hashable, Sendable {
    public var x: Float
    public var y: Float
    public var width: Float
    public var height: Float
    public var rotationDeg: Float

    public static let full = Frame(x: 0, y: 0, width: 1, height: 1)

    public init(x: Float, y: Float, width: Float, height: Float, rotationDeg: Float = 0) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.rotationDeg = rotationDeg
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            x: try c.value(.x),
            y: try c.value(.y),
            width: try c.value(.width),
            height: try c.value(.height),
            rotationDeg: try c.value(.rotationDeg, or: 0)
        )
    }
}

/// 文字の見た目。色は `#AARRGGBB`。
public struct TextStyle: Codable, Hashable, Sendable {
    public enum Align: String, Codable, Sendable {
        case left = "LEFT"
        case center = "CENTER"
        case right = "RIGHT"
    }

    /// 画面の短辺に対する割合。0.05 なら 1080p で 54 画素。
    public var size: Float
    public var color: String
    public var bold: Bool
    public var align: Align
    /// 縁取り。nil なら無し。
    public var outlineColor: String?
    /// 下地。nil なら無し。
    public var backgroundColor: String?

    public init(
        size: Float = 0.05,
        color: String = "#FFFFFFFF",
        bold: Bool = true,
        align: Align = .left,
        outlineColor: String? = "#FF000000",
        backgroundColor: String? = nil
    ) {
        self.size = size
        self.color = color
        self.bold = bold
        self.align = align
        self.outlineColor = outlineColor
        self.backgroundColor = backgroundColor
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = TextStyle()
        self.init(
            size: try c.value(.size, or: base.size),
            color: try c.value(.color, or: base.color),
            bold: try c.value(.bold, or: base.bold),
            align: try c.value(.align, or: base.align),
            // 「書いていない」（既定の縁取り）と「null」（縁取り無し）を分ける。
            outlineColor: c.contains(.outlineColor)
                ? try c.decodeIfPresent(String.self, forKey: .outlineColor)
                : base.outlineColor,
            backgroundColor: try c.decodeIfPresent(String.self, forKey: .backgroundColor)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(size, forKey: .size)
        try c.encode(color, forKey: .color)
        try c.encode(bold, forKey: .bold)
        try c.encode(align, forKey: .align)
        // 省くと、読み直したときに既定の黒い縁取りが戻ってしまうので、無しのときは null を書く。
        try c.encode(outlineColor, forKey: .outlineColor)
        try c.encodeIfPresent(backgroundColor, forKey: .backgroundColor)
    }

    private enum CodingKeys: String, CodingKey {
        case size, color, bold, align, outlineColor, backgroundColor
    }
}

/// 場面に置くもの1つ。重なり順は `Scene.layers` の並びで、後ろのものほど手前に描く。
///
/// `id` は場面の中で1つだけ。`locked` は指の操作で動かさない印で、描き方には関係しない。
public enum Layer: Hashable, Sendable {
    case camera(Camera)
    case cameraPip(CameraPip)
    case image(Image)
    case text(Text)
    case clock(Clock)
    case pinnedComment(PinnedComment)
    case alert(Alert)
    case widget(Widget)
    case feed(Feed)
    case playlist(Playlist)
    case qr(Qr)
    case comments(Comments)
    case captions(Captions)
    case drawing(Drawing)

    public var id: String { body.id }

    public var frame: Frame {
        get { body.frame }
        set { edit { $0.frame = newValue } }
    }

    public var visible: Bool {
        get { body.visible }
        set { edit { $0.visible = newValue } }
    }

    public var opacity: Float {
        get { body.opacity }
        set { edit { $0.opacity = newValue } }
    }

    public var locked: Bool {
        get { body.locked }
        set { edit { $0.locked = newValue } }
    }

    private var body: any LayerBody {
        switch self {
        case .camera(let l): l
        case .cameraPip(let l): l
        case .image(let l): l
        case .text(let l): l
        case .clock(let l): l
        case .pinnedComment(let l): l
        case .alert(let l): l
        case .widget(let l): l
        case .feed(let l): l
        case .playlist(let l): l
        case .qr(let l): l
        case .comments(let l): l
        case .captions(let l): l
        case .drawing(let l): l
        }
    }

    /// どの種類にもある欄を変える。
    mutating func edit(_ change: (inout any LayerBody) -> Void) {
        func changed<Body: LayerBody>(_ body: Body) -> Body {
            var any: any LayerBody = body
            change(&any)
            // 欄を変えるだけなので、種類は変わらない。
            return any as? Body ?? body
        }
        switch self {
        case .camera(let l): self = .camera(changed(l))
        case .cameraPip(let l): self = .cameraPip(changed(l))
        case .image(let l): self = .image(changed(l))
        case .text(let l): self = .text(changed(l))
        case .clock(let l): self = .clock(changed(l))
        case .pinnedComment(let l): self = .pinnedComment(changed(l))
        case .alert(let l): self = .alert(changed(l))
        case .widget(let l): self = .widget(changed(l))
        case .feed(let l): self = .feed(changed(l))
        case .playlist(let l): self = .playlist(changed(l))
        case .qr(let l): self = .qr(changed(l))
        case .comments(let l): self = .comments(changed(l))
        case .captions(let l): self = .captions(changed(l))
        case .drawing(let l): self = .drawing(changed(l))
        }
    }
}

/// どの種類の貼り付けにもある欄。
protocol LayerBody: Sendable {
    var id: String { get set }
    var frame: Frame { get set }
    var visible: Bool { get set }
    var opacity: Float { get set }
    var locked: Bool { get set }
}

extension Layer {
    /// 主のカメラ。場面に1つまで。`frame` を満たすように切り抜く。
    public struct Camera: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        public var facing: CameraFacing
        /// 左右を逆にして映す（鏡の見え方）。視聴者からは文字が裏返る。
        public var mirrored: Bool

        public init(
            id: String,
            frame: Frame = .full,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = true,
            facing: CameraFacing = .back,
            mirrored: Bool = false
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.facing = facing
            self.mirrored = mirrored
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame, or: .full),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: true),
                facing: try c.value(.facing, or: .back),
                mirrored: try c.value(.mirrored, or: false)
            )
        }
    }

    /// 前後同時のときの小窓。主と反対側のカメラを映す。場面に1つまで。非対応の機種では描かない。
    public struct CameraPip: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        /// 角の丸み。0 で四角、1 で短辺の半分（丸）。
        public var cornerRadius: Float
        public var mirrored: Bool

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            cornerRadius: Float = 0.15,
            mirrored: Bool = false
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.cornerRadius = cornerRadius
            self.mirrored = mirrored
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: false),
                cornerRadius: try c.value(.cornerRadius, or: 0.15),
                mirrored: try c.value(.mirrored, or: false)
            )
        }
    }

    /// 画像。縦横比を保って `frame` に収める。
    public struct Image: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        /// アプリの領域に取り込んだ画像の名前。端末の写真の場所は持たない（消える・読めなくなるため）。
        public var assetId: String

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            assetId: String
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.assetId = assetId
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: false),
                assetId: try c.value(.assetId)
            )
        }
    }

    /// 文字。
    public struct Text: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        public var text: String
        public var style: TextStyle
        public var motion: TextMotion

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            text: String,
            style: TextStyle = TextStyle(),
            motion: TextMotion = .none
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.text = text
            self.style = style
            self.motion = motion
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: false),
                text: try c.value(.text),
                style: try c.value(.style, or: TextStyle()),
                motion: try c.value(.motion, or: .none)
            )
        }
    }

    /// 時計。
    public struct Clock: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        /// 日時の書式。両 OS で通る Unicode（UTS #35）の書き方。秒を入れなければ毎分だけ描き直す。
        public var pattern: String
        /// 例 `Europe/Sofia`。nil なら端末の時間帯（旅先で自動で変わる）。
        public var timeZone: String?
        public var style: TextStyle

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            pattern: String = "HH:mm",
            timeZone: String? = nil,
            style: TextStyle = TextStyle()
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.pattern = pattern
            self.timeZone = timeZone
            self.style = style
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: false),
                pattern: try c.value(.pattern, or: "HH:mm"),
                timeZone: try c.decodeIfPresent(String.self, forKey: .timeZone),
                style: try c.value(.style, or: TextStyle())
            )
        }
    }

    /// 固定したコメント。中身は `OverlayContent.pinnedComment`。固定が無いあいだは描かない。
    public struct PinnedComment: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        public var showAuthor: Bool
        public var style: TextStyle
        /// 固定してからこの長さで消す。nil なら、固定を外すまで出す。
        public var hideAfterMs: Int64?

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            showAuthor: Bool = true,
            style: TextStyle = TextStyle(backgroundColor: "#99000000"),
            hideAfterMs: Int64? = nil
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.showAuthor = showAuthor
            self.style = style
            self.hideAfterMs = hideAfterMs
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: false),
                showAuthor: try c.value(.showAuthor, or: true),
                style: try c.value(.style, or: TextStyle(backgroundColor: "#99000000")),
                hideAfterMs: try c.decodeIfPresent(Int64.self, forKey: .hideAfterMs)
            )
        }
    }

    /// 投げ銭・メンバー加入の通知。中身は `OverlayContent.alert`。通知が無いあいだは描かない。
    public struct Alert: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        public var durationMs: Int64
        /// これより低い段の投げ銭は知らせない。0 なら全部。
        public var minTier: Int
        public var showMembers: Bool
        public var imageAssetId: String?
        public var soundAssetId: String?
        public var soundVolume: Float
        public var style: TextStyle

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            durationMs: Int64 = 8_000,
            minTier: Int = 0,
            showMembers: Bool = true,
            imageAssetId: String? = nil,
            soundAssetId: String? = nil,
            soundVolume: Float = 0.8,
            style: TextStyle = TextStyle(align: .center)
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.durationMs = durationMs
            self.minTier = minTier
            self.showMembers = showMembers
            self.imageAssetId = imageAssetId
            self.soundAssetId = soundAssetId
            self.soundVolume = soundVolume
            self.style = style
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: false),
                durationMs: try c.value(.durationMs, or: 8_000),
                minTier: try c.value(.minTier, or: 0),
                showMembers: try c.value(.showMembers, or: true),
                imageAssetId: try c.decodeIfPresent(String.self, forKey: .imageAssetId),
                soundAssetId: try c.decodeIfPresent(String.self, forKey: .soundAssetId),
                soundVolume: try c.value(.soundVolume, or: 0.8),
                style: try c.value(.style, or: TextStyle(align: .center))
            )
        }
    }

    /// ブラウザのウィジェット（F-07）。変化のあったときだけ取り込む。
    ///
    /// `url` には投げ銭サービスの鍵が入っていることが多いので、**秘密として扱う**: ログ・計測の記録・要望の送信に入れない。
    /// 知らないページを開くので、アプリの機能に触れる橋渡し（JavaScript から呼べる口）を付けない。
    public struct Widget: Codable, Hashable, Sendable, LayerBody, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        public var url: String
        /// ページから見た画面の大きさ（CSS の画素）。
        public var pageWidth: Int
        public var pageHeight: Int
        /// 更新頻度の上限。熱の制御がさらに下げる。
        public var maxFps: Int

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            url: String,
            pageWidth: Int = 800,
            pageHeight: Int = 600,
            maxFps: Int = 15
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.url = url
            self.pageWidth = pageWidth
            self.pageHeight = pageHeight
            self.maxFps = maxFps
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: false),
                url: try c.value(.url),
                pageWidth: try c.value(.pageWidth, or: 800),
                pageHeight: try c.value(.pageHeight, or: 600),
                maxFps: try c.value(.maxFps, or: 15)
            )
        }

        /// `print` や補間で文字にしても、URL を出さない。
        public var description: String { "Widget(id: \(id), frame: \(frame), url: ***)" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: ["id": id, "frame": frame, "url": "***"]) }
    }
}

extension Layer: Codable {
    public init(from decoder: any Decoder) throws {
        switch try decoder.typeName() {
        case "camera": self = .camera(try Camera(from: decoder))
        case "cameraPip": self = .cameraPip(try CameraPip(from: decoder))
        case "image": self = .image(try Image(from: decoder))
        case "text": self = .text(try Text(from: decoder))
        case "clock": self = .clock(try Clock(from: decoder))
        case "pinnedComment": self = .pinnedComment(try PinnedComment(from: decoder))
        case "alert": self = .alert(try Alert(from: decoder))
        case "widget": self = .widget(try Widget(from: decoder))
        case "feed": self = .feed(try Feed(from: decoder))
        case "playlist": self = .playlist(try Playlist(from: decoder))
        case "qr": self = .qr(try Qr(from: decoder))
        case "comments": self = .comments(try Comments(from: decoder))
        case "captions": self = .captions(try Captions(from: decoder))
        case "drawing": self = .drawing(try Drawing(from: decoder))
        case let name: throw decoder.unknownType(name)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .camera(let l): try encoder.encode(type: "camera", l)
        case .cameraPip(let l): try encoder.encode(type: "cameraPip", l)
        case .image(let l): try encoder.encode(type: "image", l)
        case .text(let l): try encoder.encode(type: "text", l)
        case .clock(let l): try encoder.encode(type: "clock", l)
        case .pinnedComment(let l): try encoder.encode(type: "pinnedComment", l)
        case .alert(let l): try encoder.encode(type: "alert", l)
        case .widget(let l): try encoder.encode(type: "widget", l)
        case .feed(let l): try encoder.encode(type: "feed", l)
        case .playlist(let l): try encoder.encode(type: "playlist", l)
        case .qr(let l): try encoder.encode(type: "qr", l)
        case .comments(let l): try encoder.encode(type: "comments", l)
        case .captions(let l): try encoder.encode(type: "captions", l)
        case .drawing(let l): try encoder.encode(type: "drawing", l)
        }
    }
}

/// 場面。縦と横は別の場面として持つ（置き場所の意味が変わるため）。
public struct Scene: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var orientation: Orientation
    /// 奥から手前の順。
    public var layers: [Layer]

    public static let defaultLayers: [Layer] = [.camera(Layer.Camera(id: "camera"))]

    public init(id: String, name: String, orientation: Orientation = .portrait, layers: [Layer] = Scene.defaultLayers) {
        self.id = id
        self.name = name
        self.orientation = orientation
        self.layers = layers
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.value(.id),
            name: try c.value(.name),
            orientation: try c.value(.orientation, or: .portrait),
            layers: try c.value(.layers, or: Scene.defaultLayers)
        )
    }
}

/// 保存する単位。
public struct SceneCollection: Codable, Hashable, Sendable {
    /// 保存の形の版。古いアプリが読めない変え方をするときだけ上げる。
    public let version: Int
    public var activeSceneId: String
    public var scenes: [Scene]
    /// 配信の始めに流す場面。nil なら、すぐ `activeSceneId` から始める。
    public var opening: Opening?

    public init(version: Int = SceneCodec.version, activeSceneId: String, scenes: [Scene], opening: Opening? = nil) {
        self.version = version
        self.activeSceneId = activeSceneId
        self.scenes = scenes
        self.opening = opening
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            version: try c.value(.version, or: SceneCodec.version),
            activeSceneId: try c.value(.activeSceneId),
            scenes: try c.value(.scenes),
            opening: try c.decodeIfPresent(Opening.self, forKey: .opening)
        )
    }

    /// カメラだけの場面1つ。
    public static func cameraOnly(name: String = "カメラ", orientation: Orientation = .portrait) -> SceneCollection {
        SceneCollection(activeSceneId: "main", scenes: [Scene(id: "main", name: name, orientation: orientation)])
    }

    /// いま使う場面。`SceneCodec.validate` を通ったものなら必ずある。
    public var active: Scene? { scenes.first { $0.id == activeSceneId } }
}

/// オープニング（F-22）。始めてから `durationMs` だけ `sceneId` を映し、使っている場面に自動で移る。
public struct Opening: Codable, Hashable, Sendable {
    public var sceneId: String
    public var durationMs: Int64

    public init(sceneId: String, durationMs: Int64 = 30_000) {
        self.sceneId = sceneId
        self.durationMs = durationMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(sceneId: try c.value(.sceneId), durationMs: try c.value(.durationMs, or: 30_000))
    }
}
