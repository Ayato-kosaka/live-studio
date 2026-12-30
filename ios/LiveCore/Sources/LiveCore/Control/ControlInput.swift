/// 熱の状態。Android の `PowerManager.THERMAL_STATUS_*` と同じ段。iOS は次の対応で読み替える:
///
/// | `ProcessInfo.thermalState` | ここ | カメラの `systemPressureState.level` | ここ |
/// |---|---|---|---|
/// | nominal | none | nominal | none |
/// | fair | light | fair | light |
/// | serious | severe | serious | severe |
/// | critical | critical | critical | critical |
/// | | | shutdown | shutdown |
public enum ThermalStatus: String, Codable, Sendable, OrderedCase {
    case none = "NONE"
    case light = "LIGHT"
    case moderate = "MODERATE"
    case severe = "SEVERE"
    case critical = "CRITICAL"
    case emergency = "EMERGENCY"
    case shutdown = "SHUTDOWN"
}

/// 自動制御への入力。`atMs` は `LiveClock.monotonicMs()`。同じ値か、前より大きい値だけを渡す。
public enum ControlInput: Equatable, Sendable {
    case thermal(ThermalInput)
    case network(NetworkInput)
    case tick(TickInput)

    public var atMs: Int64 {
        switch self {
        case .thermal(let input): input.atMs
        case .network(let input): input.atMs
        case .tick(let input): input.atMs
        }
    }
}

/// 熱の入力。取れないものは nil。目安は10秒に1回と、OS が段の変化を知らせたとき。
public struct ThermalInput: Codable, Equatable, Sendable {
    public var atMs: Int64
    public var status: ThermalStatus?
    /// 10秒先の予測。1.0 が SEVERE の境目（Android だけ）。
    public var headroom: Float?
    public var batteryC: Float?
    /// カメラの圧力（iOS だけ）。
    public var cameraStatus: ThermalStatus?

    public init(
        atMs: Int64,
        status: ThermalStatus? = nil,
        headroom: Float? = nil,
        batteryC: Float? = nil,
        cameraStatus: ThermalStatus? = nil
    ) {
        self.atMs = atMs
        self.status = status
        self.headroom = headroom
        self.batteryC = batteryC
        self.cameraStatus = cameraStatus
    }
}

/// 送信の状況。1秒に1回。再接続の途中も渡す（`connected` = false）。
public struct NetworkInput: Codable, Equatable, Sendable {
    public var atMs: Int64
    public var connected: Bool
    /// 送信待ちのうち、いちばん古いものからいちばん新しいものまでの長さ。
    public var queuedMs: Int64
    public var queuedBytes: Int64
    /// 直前の1秒に実際に送れた量。
    public var sentKbps: Int
    /// 送信を始めてから捨てた映像フレームの累計。
    public var droppedVideoFrames: Int64

    public init(
        atMs: Int64,
        connected: Bool,
        queuedMs: Int64,
        queuedBytes: Int64,
        sentKbps: Int,
        droppedVideoFrames: Int64 = 0
    ) {
        self.atMs = atMs
        self.connected = connected
        self.queuedMs = queuedMs
        self.queuedBytes = queuedBytes
        self.sentKbps = sentKbps
        self.droppedVideoFrames = droppedVideoFrames
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            atMs: try c.value(.atMs),
            connected: try c.value(.connected),
            queuedMs: try c.value(.queuedMs),
            queuedBytes: try c.value(.queuedBytes),
            sentKbps: try c.value(.sentKbps),
            droppedVideoFrames: try c.value(.droppedVideoFrames, or: 0)
        )
    }
}

/// 時刻だけを進める。新しい測定が無くても、回復の60秒を数えるために使う。
public struct TickInput: Codable, Equatable, Sendable {
    public var atMs: Int64

    public init(atMs: Int64) {
        self.atMs = atMs
    }
}

extension ControlInput: Codable {
    public init(from decoder: any Decoder) throws {
        switch try decoder.typeName() {
        case "thermal": self = .thermal(try ThermalInput(from: decoder))
        case "network": self = .network(try NetworkInput(from: decoder))
        case "tick": self = .tick(try TickInput(from: decoder))
        case let name: throw decoder.unknownType(name)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .thermal(let input): try encoder.encode(type: "thermal", input)
        case .network(let input): try encoder.encode(type: "network", input)
        case .tick(let input): try encoder.encode(type: "tick", input)
        }
    }
}
