public enum Orientation: String, Codable, Sendable {
    case portrait = "PORTRAIT"
    case landscape = "LANDSCAPE"
}

public enum CameraFacing: String, Codable, Sendable {
    case back = "BACK"
    case front = "FRONT"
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

    public var id: String {
        get {
            switch self {
            case .camera(let l): l.id
            case .cameraPip(let l): l.id
            case .image(let l): l.id
            case .text(let l): l.id
            case .clock(let l): l.id
            case .pinnedComment(let l): l.id
            case .alert(let l): l.id
            case .widget(let l): l.id
            }
        }
    }

    public var frame: Frame {
        get {
            switch self {
            case .camera(let l): l.frame
            case .cameraPip(let l): l.frame
            case .image(let l): l.frame
            case .text(let l): l.frame
            case .clock(let l): l.frame
            case .pinnedComment(let l): l.frame
            case .alert(let l): l.frame
            case .widget(let l): l.frame
            }
        }
        set {
            switch self {
            case .camera(var l):
                l.frame = newValue
                self = .camera(l)
            case .cameraPip(var l):
                l.frame = newValue
                self = .cameraPip(l)
            case .image(var l):
                l.frame = newValue
                self = .image(l)
            case .text(var l):
                l.frame = newValue
                self = .text(l)
            case .clock(var l):
                l.frame = newValue
                self = .clock(l)
            case .pinnedComment(var l):
                l.frame = newValue
                self = .pinnedComment(l)
            case .alert(var l):
                l.frame = newValue
                self = .alert(l)
            case .widget(var l):
                l.frame = newValue
                self = .widget(l)
            }
        }
    }

    public var visible: Bool {
        get {
            switch self {
            case .camera(let l): l.visible
            case .cameraPip(let l): l.visible
            case .image(let l): l.visible
            case .text(let l): l.visible
            case .clock(let l): l.visible
            case .pinnedComment(let l): l.visible
            case .alert(let l): l.visible
            case .widget(let l): l.visible
            }
        }
        set {
            switch self {
            case .camera(var l):
                l.visible = newValue
                self = .camera(l)
            case .cameraPip(var l):
                l.visible = newValue
                self = .cameraPip(l)
            case .image(var l):
                l.visible = newValue
                self = .image(l)
            case .text(var l):
                l.visible = newValue
                self = .text(l)
            case .clock(var l):
                l.visible = newValue
                self = .clock(l)
            case .pinnedComment(var l):
                l.visible = newValue
                self = .pinnedComment(l)
            case .alert(var l):
                l.visible = newValue
                self = .alert(l)
            case .widget(var l):
                l.visible = newValue
                self = .widget(l)
            }
        }
    }

    public var opacity: Float {
        get {
            switch self {
            case .camera(let l): l.opacity
            case .cameraPip(let l): l.opacity
            case .image(let l): l.opacity
            case .text(let l): l.opacity
            case .clock(let l): l.opacity
            case .pinnedComment(let l): l.opacity
            case .alert(let l): l.opacity
            case .widget(let l): l.opacity
            }
        }
        set {
            switch self {
            case .camera(var l):
                l.opacity = newValue
                self = .camera(l)
            case .cameraPip(var l):
                l.opacity = newValue
                self = .cameraPip(l)
            case .image(var l):
                l.opacity = newValue
                self = .image(l)
            case .text(var l):
                l.opacity = newValue
                self = .text(l)
            case .clock(var l):
                l.opacity = newValue
                self = .clock(l)
            case .pinnedComment(var l):
                l.opacity = newValue
                self = .pinnedComment(l)
            case .alert(var l):
                l.opacity = newValue
                self = .alert(l)
            case .widget(var l):
                l.opacity = newValue
                self = .widget(l)
            }
        }
    }

    public var locked: Bool {
        get {
            switch self {
            case .camera(let l): l.locked
            case .cameraPip(let l): l.locked
            case .image(let l): l.locked
            case .text(let l): l.locked
            case .clock(let l): l.locked
            case .pinnedComment(let l): l.locked
            case .alert(let l): l.locked
            case .widget(let l): l.locked
            }
        }
        set {
            switch self {
            case .camera(var l):
                l.locked = newValue
                self = .camera(l)
            case .cameraPip(var l):
                l.locked = newValue
                self = .cameraPip(l)
            case .image(var l):
                l.locked = newValue
                self = .image(l)
            case .text(var l):
                l.locked = newValue
                self = .text(l)
            case .clock(var l):
                l.locked = newValue
                self = .clock(l)
            case .pinnedComment(var l):
                l.locked = newValue
                self = .pinnedComment(l)
            case .alert(var l):
                l.locked = newValue
                self = .alert(l)
            case .widget(var l):
                l.locked = newValue
                self = .widget(l)
            }
        }
    }
}

extension Layer {
    /// 主のカメラ。場面に1つまで。`frame` を満たすように切り抜く。
    public struct Camera: Codable, Hashable, Sendable {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        public var facing: CameraFacing

        public init(
            id: String,
            frame: Frame = .full,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = true,
            facing: CameraFacing = .back
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.facing = facing
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame, or: .full),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: true),
                facing: try c.value(.facing, or: .back)
            )
        }
    }

    /// 前後同時のときの小窓。主と反対側のカメラを映す。場面に1つまで。非対応の機種では描かない。
    public struct CameraPip: Codable, Hashable, Sendable {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        /// 角の丸み。0 で四角、1 で短辺の半分（丸）。
        public var cornerRadius: Float

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            cornerRadius: Float = 0.15
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.cornerRadius = cornerRadius
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: false),
                cornerRadius: try c.value(.cornerRadius, or: 0.15)
            )
        }
    }

    /// 画像。縦横比を保って `frame` に収める。
    public struct Image: Codable, Hashable, Sendable {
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
    public struct Text: Codable, Hashable, Sendable {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        public var text: String
        public var style: TextStyle

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            text: String,
            style: TextStyle = TextStyle()
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.text = text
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
                text: try c.value(.text),
                style: try c.value(.style, or: TextStyle())
            )
        }
    }

    /// 時計。
    public struct Clock: Codable, Hashable, Sendable {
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
    public struct PinnedComment: Codable, Hashable, Sendable {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        public var showAuthor: Bool
        public var style: TextStyle

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            showAuthor: Bool = true,
            style: TextStyle = TextStyle(backgroundColor: "#99000000")
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.showAuthor = showAuthor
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
                showAuthor: try c.value(.showAuthor, or: true),
                style: try c.value(.style, or: TextStyle(backgroundColor: "#99000000"))
            )
        }
    }

    /// 投げ銭・メンバー加入の通知。中身は `OverlayContent.alert`。通知が無いあいだは描かない。
    public struct Alert: Codable, Hashable, Sendable {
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
    public struct Widget: Codable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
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

    public init(version: Int = SceneCodec.version, activeSceneId: String, scenes: [Scene]) {
        self.version = version
        self.activeSceneId = activeSceneId
        self.scenes = scenes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            version: try c.value(.version, or: SceneCodec.version),
            activeSceneId: try c.value(.activeSceneId),
            scenes: try c.value(.scenes)
        )
    }

    /// いま使う場面。`SceneCodec.validate` を通ったものなら必ずある。
    public var active: Scene? { scenes.first { $0.id == activeSceneId } }
}
