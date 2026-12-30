/// リモコン（F-19）から配信中の端末への頼み。JSON の形は Android と同じ（`testdata/companion/`）で、互いに操作できる。
///
/// 「いまと逆にする」という頼みは作らない。届くのが遅れて2回押されても、押した人の思ったとおりになるように、いつも行き先の値を送る。
/// 使えない頼み（無い場面・対応していない倍率など）は、受けた側が黙って捨てる。配信は止めない。
public enum CompanionCommand: Equatable, Sendable {
    case micMuted(muted: Bool)
    /// カメラを止めて、待機の絵に替える。
    case cameraOff(off: Bool)
    case frontCamera(front: Bool)
    case zoom(zoom: Float)
    case exposure(ev: Float)
    case torch(on: Bool)
    case switchScene(sceneId: String)
    /// いまの場面の貼り付けを、出す・隠す。
    case showLayer(layerId: String, visible: Bool)
    case unpinComment
    /// 0 で止める。曲は、配信中の端末で選んでおいたもの。
    case bgmVolume(volume: Float)
    case react(kind: ReactionKind)
    case record(on: Bool)
    /// 配信を終える。リモコンの側で1度確かめてから送る。
    case endLive
}

extension CompanionCommand: Codable {
    private enum Key: String, CodingKey {
        case type, muted, off, front, zoom, ev, on, sceneId, layerId, visible, volume, kind
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        switch try decoder.typeName() {
        case "micMuted": self = .micMuted(muted: try c.value(.muted))
        case "cameraOff": self = .cameraOff(off: try c.value(.off))
        case "frontCamera": self = .frontCamera(front: try c.value(.front))
        case "zoom": self = .zoom(zoom: try c.value(.zoom))
        case "exposure": self = .exposure(ev: try c.value(.ev))
        case "torch": self = .torch(on: try c.value(.on))
        case "switchScene": self = .switchScene(sceneId: try c.value(.sceneId))
        case "showLayer": self = .showLayer(layerId: try c.value(.layerId), visible: try c.value(.visible))
        case "unpinComment": self = .unpinComment
        case "bgmVolume": self = .bgmVolume(volume: try c.value(.volume))
        case "react": self = .react(kind: try c.value(.kind))
        case "record": self = .record(on: try c.value(.on))
        case "endLive": self = .endLive
        case let name: throw decoder.unknownType(name)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        func put(_ type: String, _ key: Key, _ value: some Encodable) throws {
            try c.encode(type, forKey: .type)
            try c.encode(value, forKey: key)
        }
        switch self {
        case .micMuted(let muted): try put("micMuted", .muted, muted)
        case .cameraOff(let off): try put("cameraOff", .off, off)
        case .frontCamera(let front): try put("frontCamera", .front, front)
        case .zoom(let zoom): try put("zoom", .zoom, zoom)
        case .exposure(let ev): try put("exposure", .ev, ev)
        case .torch(let on): try put("torch", .on, on)
        case .switchScene(let sceneId): try put("switchScene", .sceneId, sceneId)
        case .showLayer(let layerId, let visible):
            try put("showLayer", .layerId, layerId)
            try c.encode(visible, forKey: .visible)
        case .unpinComment: try c.encode("unpinComment", forKey: .type)
        case .bgmVolume(let volume): try put("bgmVolume", .volume, volume)
        case .react(let kind): try put("react", .kind, kind)
        case .record(let on): try put("record", .on, on)
        case .endLive: try c.encode("endLive", forKey: .type)
        }
    }
}

/// 配信中の端末からリモコンへ、変わったときと1秒ごとに送る、いまの様子。秘密（配信キー・ウィジェットの URL）とコメントの中身は入れない。
public struct CompanionStatus: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public struct LayerItem: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var visible: Bool

        public init(id: String, name: String, visible: Bool) {
            self.id = id
            self.name = name
            self.visible = visible
        }
    }

    public var live: Bool
    /// 配信を始めてからの長さ。始めていなければ 0。
    public var elapsedMs: Int64 = 0
    public var reconnecting: Bool = false
    public var micMuted: Bool = false
    public var cameraOff: Bool = false
    public var frontCamera: Bool = false
    public var zoom: Float = 1
    public var minZoom: Float = 1
    public var maxZoom: Float = 1
    public var exposureEv: Float = 0
    public var torch: Bool = false
    public var recording: Bool = false
    public var bgmVolume: Float = 0
    public var commentPinned: Bool = false
    public var activeSceneId: String? = nil
    public var scenes: [Item] = []
    /// いまの場面の貼り付け。
    public var layers: [LayerItem] = []
    public var thermalLevel: ThermalLevel = .normal
    public var batteryPercent: Int? = nil
    public var sentKbps: Int = 0
    public var fps: Int = 0
    public var viewers: Int64? = nil

    public init(live: Bool) {
        self.live = live
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        live = try c.value(.live)
        elapsedMs = try c.value(.elapsedMs, or: 0)
        reconnecting = try c.value(.reconnecting, or: false)
        micMuted = try c.value(.micMuted, or: false)
        cameraOff = try c.value(.cameraOff, or: false)
        frontCamera = try c.value(.frontCamera, or: false)
        zoom = try c.value(.zoom, or: 1)
        minZoom = try c.value(.minZoom, or: 1)
        maxZoom = try c.value(.maxZoom, or: 1)
        exposureEv = try c.value(.exposureEv, or: 0)
        torch = try c.value(.torch, or: false)
        recording = try c.value(.recording, or: false)
        bgmVolume = try c.value(.bgmVolume, or: 0)
        commentPinned = try c.value(.commentPinned, or: false)
        activeSceneId = try c.decodeIfPresent(String.self, forKey: .activeSceneId)
        scenes = try c.value(.scenes, or: [])
        layers = try c.value(.layers, or: [])
        thermalLevel = try c.value(.thermalLevel, or: .normal)
        batteryPercent = try c.decodeIfPresent(Int.self, forKey: .batteryPercent)
        sentKbps = try c.value(.sentKbps, or: 0)
        fps = try c.value(.fps, or: 0)
        viewers = try c.decodeIfPresent(Int64.self, forKey: .viewers)
    }
}
