extension Layer {
    /// 外から届く映像（F-17・F-20）。同じ `source` は場面に1つまで。届いていないあいだは描かない。
    public struct Feed: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        public var source: FeedSource
        /// true なら `frame` を満たすように切り抜く。false なら縦横比を保って収める。
        public var fill: Bool
        /// 角の丸み。0 で四角、1 で短辺の半分（丸）。
        public var cornerRadius: Float

        public init(
            id: String,
            frame: Frame = .full,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            source: FeedSource,
            fill: Bool = false,
            cornerRadius: Float = 0
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.source = source
            self.fill = fill
            self.cornerRadius = cornerRadius
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame, or: .full),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: false),
                source: try c.value(.source),
                fill: try c.value(.fill, or: false),
                cornerRadius: try c.value(.cornerRadius, or: 0)
            )
        }
    }

    /// 端末に取り込んだ動画・画像・曲を順に流す（F-22）。復号器を1つ使うので、場面に1つまで。
    public struct Playlist: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        /// 流す順。画像は `stillMs` だけ出す。曲のあいだは絵を出さない。
        public var assetIds: [String]
        public var loop: Bool
        public var volume: Float
        public var stillMs: Int64

        public init(
            id: String,
            frame: Frame = .full,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            assetIds: [String],
            loop: Bool = true,
            volume: Float = 0.8,
            stillMs: Int64 = 8_000
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.assetIds = assetIds
            self.loop = loop
            self.volume = volume
            self.stillMs = stillMs
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame, or: .full),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: false),
                assetIds: try c.value(.assetIds),
                loop: try c.value(.loop, or: true),
                volume: try c.value(.volume, or: 0.8),
                stillMs: try c.value(.stillMs, or: 8_000)
            )
        }
    }

    /// QR コード（F-24）。
    public struct Qr: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        /// 読み取ると出る URL や文字。
        public var content: String
        public var color: String
        public var backgroundColor: String

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            content: String,
            color: String = "#FF000000",
            backgroundColor: String = "#FFFFFFFF"
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.content = content
            self.color = color
            self.backgroundColor = backgroundColor
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: false),
                content: try c.value(.content),
                color: try c.value(.color, or: "#FF000000"),
                backgroundColor: try c.value(.backgroundColor, or: "#FFFFFFFF")
            )
        }
    }

    /// コメントを流れるまま配信に重ねる（F-26）。中身は `OverlayContent.comments`。場面に1つまで。
    public struct Comments: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        /// 同時に出す件数。
        public var maxCount: Int
        /// 届いてからこの長さで消す。nil なら、新しいコメントに押し出されるまで出す。
        public var hideAfterMs: Int64?
        public var showAuthor: Bool
        public var style: TextStyle

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            maxCount: Int = 5,
            hideAfterMs: Int64? = nil,
            showAuthor: Bool = true,
            style: TextStyle = TextStyle(size: 0.035, backgroundColor: "#99000000")
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.maxCount = maxCount
            self.hideAfterMs = hideAfterMs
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
                maxCount: try c.value(.maxCount, or: 5),
                hideAfterMs: try c.decodeIfPresent(Int64.self, forKey: .hideAfterMs),
                showAuthor: try c.value(.showAuthor, or: true),
                style: try c.value(.style, or: TextStyle(size: 0.035, backgroundColor: "#99000000"))
            )
        }
    }

    /// 話した言葉の字幕（F-21）。中身は `OverlayContent.caption`。場面に1つまで。話していないあいだは描かない。
    public struct Captions: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        public var style: TextStyle

        public init(
            id: String,
            frame: Frame,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = false,
            style: TextStyle = TextStyle(align: .center, backgroundColor: "#99000000")
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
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
                style: try c.value(.style, or: TextStyle(align: .center, backgroundColor: "#99000000"))
            )
        }
    }

    /// 指で描いた線（F-23）。場面に1つまで。指の操作で絵ごと動かないよう、はじめから固定する。
    public struct Drawing: Codable, Hashable, Sendable, LayerBody {
        public internal(set) var id: String
        public var frame: Frame
        public var visible: Bool
        public var opacity: Float
        public var locked: Bool
        /// 描いた順。
        public var strokes: [Stroke]

        public init(
            id: String,
            frame: Frame = .full,
            visible: Bool = true,
            opacity: Float = 1,
            locked: Bool = true,
            strokes: [Stroke] = []
        ) {
            self.id = id
            self.frame = frame
            self.visible = visible
            self.opacity = opacity
            self.locked = locked
            self.strokes = strokes
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                frame: try c.value(.frame, or: .full),
                visible: try c.value(.visible, or: true),
                opacity: try c.value(.opacity, or: 1),
                locked: try c.value(.locked, or: true),
                strokes: try c.value(.strokes, or: [])
            )
        }
    }
}

/// 線1本。
public struct Stroke: Codable, Hashable, Sendable {
    /// 点の並び。x・y の順に交互で、貼り付けの幅・高さを 1 とする割合。
    public var points: [Float]
    public var color: String
    /// 太さ。画面の短辺に対する割合。
    public var width: Float

    public init(points: [Float], color: String = "#FFFFFFFF", width: Float = 0.01) {
        self.points = points
        self.color = color
        self.width = width
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            points: try c.value(.points),
            color: try c.value(.color, or: "#FFFFFFFF"),
            width: try c.value(.width, or: 0.01)
        )
    }
}
