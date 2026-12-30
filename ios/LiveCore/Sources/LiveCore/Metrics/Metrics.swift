import Foundation

/// 記録の1行。個人の情報・コメントの本文・配信キー・URL を入れない（書き出して他の人に見せるため）。
public enum LogRecord: Equatable, Sendable {
    case header(SessionHeader)
    case sample(MetricSample)
    case mark(SessionMark)
}

extension LogRecord: Codable {
    public init(from decoder: any Decoder) throws {
        switch try decoder.typeName() {
        case "header": self = .header(try SessionHeader(from: decoder))
        case "sample": self = .sample(try MetricSample(from: decoder))
        case "mark": self = .mark(try SessionMark(from: decoder))
        case let name: throw decoder.unknownType(name)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .header(let record): try encoder.encode(type: "header", record)
        case .sample(let record): try encoder.encode(type: "sample", record)
        case .mark(let record): try encoder.encode(type: "mark", record)
        }
    }
}

/// 最初の1行。
public struct SessionHeader: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public let version: Int
    public let sessionId: String
    public let startedAtEpochMs: Int64
    /// 例 `SM-A566B`・`iPhone12,3`。端末を特定できる番号は入れない。
    public let deviceModel: String
    public let osVersion: String
    public let appVersion: String
    /// 効いていた遠隔の設定の名前（`RemoteDecision.revision`）。
    public let remoteRevision: String?
    /// YouTube から受け取った数（視聴者数とコメントの件数）を消した後の記録。
    public var withoutYouTube: Bool

    public init(
        version: Int = SessionHeader.currentVersion,
        sessionId: String,
        startedAtEpochMs: Int64,
        deviceModel: String,
        osVersion: String,
        appVersion: String,
        remoteRevision: String? = nil,
        withoutYouTube: Bool = false
    ) {
        self.version = version
        self.sessionId = sessionId
        self.startedAtEpochMs = startedAtEpochMs
        self.deviceModel = deviceModel
        self.osVersion = osVersion
        self.appVersion = appVersion
        self.remoteRevision = remoteRevision
        self.withoutYouTube = withoutYouTube
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            version: try c.value(.version, or: Self.currentVersion),
            sessionId: try c.value(.sessionId),
            startedAtEpochMs: try c.value(.startedAtEpochMs),
            deviceModel: try c.value(.deviceModel),
            osVersion: try c.value(.osVersion),
            appVersion: try c.value(.appVersion),
            remoteRevision: try c.decodeIfPresent(String.self, forKey: .remoteRevision),
            withoutYouTube: try c.value(.withoutYouTube, or: false)
        )
    }
}

/// 1秒ごとの計測（F-14）。`atMs` は配信の開始からの経過。機種により取れない値は nil のままにし、0 で埋めない。
public struct MetricSample: Codable, Equatable, Sendable {
    public var atMs: Int64
    public var quality: QualityState
    /// 直前の1秒に符号化器から出たコマ数。
    public var encodedFps: Float
    /// 直前の1秒に送れた量。
    public var sentKbps: Int
    public var queuedMs: Int64
    /// 累計。合成・符号化が間に合わず落としたもの。
    public var droppedByEncoder: Int64
    /// 累計。回線が足りず送信待ちから捨てたもの。
    public var droppedByNetwork: Int64
    public var connected: Bool
    public var network: NetworkKind?
    public var thermalStatus: ThermalStatus?
    public var headroom: Float?
    public var batteryC: Float?
    /// 0〜100。
    public var batteryPercent: Int?
    /// 電池の電流。放電が負。
    public var batteryCurrentMa: Int?
    public var charging: Bool?
    /// アプリの処理時間の割合。1コアを使い切ると 100。
    public var cpuPercent: Float?
    public var memoryMb: Int?
    /// コメントの累計（間引く前）。
    public var chatReceived: Int64
    /// 届いてから渡すまでの遅れの最大。
    public var chatLagMs: Int64?
    public var viewers: Int64?

    public init(
        atMs: Int64,
        quality: QualityState,
        encodedFps: Float,
        sentKbps: Int,
        queuedMs: Int64,
        droppedByEncoder: Int64,
        droppedByNetwork: Int64,
        connected: Bool,
        network: NetworkKind? = nil,
        thermalStatus: ThermalStatus? = nil,
        headroom: Float? = nil,
        batteryC: Float? = nil,
        batteryPercent: Int? = nil,
        batteryCurrentMa: Int? = nil,
        charging: Bool? = nil,
        cpuPercent: Float? = nil,
        memoryMb: Int? = nil,
        chatReceived: Int64 = 0,
        chatLagMs: Int64? = nil,
        viewers: Int64? = nil
    ) {
        self.atMs = atMs
        self.quality = quality
        self.encodedFps = encodedFps
        self.sentKbps = sentKbps
        self.queuedMs = queuedMs
        self.droppedByEncoder = droppedByEncoder
        self.droppedByNetwork = droppedByNetwork
        self.connected = connected
        self.network = network
        self.thermalStatus = thermalStatus
        self.headroom = headroom
        self.batteryC = batteryC
        self.batteryPercent = batteryPercent
        self.batteryCurrentMa = batteryCurrentMa
        self.charging = charging
        self.cpuPercent = cpuPercent
        self.memoryMb = memoryMb
        self.chatReceived = chatReceived
        self.chatLagMs = chatLagMs
        self.viewers = viewers
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            atMs: try c.value(.atMs),
            quality: try c.value(.quality),
            encodedFps: try c.value(.encodedFps),
            sentKbps: try c.value(.sentKbps),
            queuedMs: try c.value(.queuedMs),
            droppedByEncoder: try c.value(.droppedByEncoder),
            droppedByNetwork: try c.value(.droppedByNetwork),
            connected: try c.value(.connected),
            network: try c.decodeIfPresent(NetworkKind.self, forKey: .network),
            thermalStatus: try c.decodeIfPresent(ThermalStatus.self, forKey: .thermalStatus),
            headroom: try c.decodeIfPresent(Float.self, forKey: .headroom),
            batteryC: try c.decodeIfPresent(Float.self, forKey: .batteryC),
            batteryPercent: try c.decodeIfPresent(Int.self, forKey: .batteryPercent),
            batteryCurrentMa: try c.decodeIfPresent(Int.self, forKey: .batteryCurrentMa),
            charging: try c.decodeIfPresent(Bool.self, forKey: .charging),
            cpuPercent: try c.decodeIfPresent(Float.self, forKey: .cpuPercent),
            memoryMb: try c.decodeIfPresent(Int.self, forKey: .memoryMb),
            chatReceived: try c.value(.chatReceived, or: 0),
            chatLagMs: try c.decodeIfPresent(Int64.self, forKey: .chatLagMs),
            viewers: try c.decodeIfPresent(Int64.self, forKey: .viewers)
        )
    }
}

public enum MarkKind: String, Codable, Sendable, CaseIterable {
    case streamStarted = "STREAM_STARTED"
    case streamStopped = "STREAM_STOPPED"
    case disconnected = "DISCONNECTED"
    case reconnected = "RECONNECTED"
    case qualityChanged = "QUALITY_CHANGED"
    case recordingStarted = "RECORDING_STARTED"
    case recordingStopped = "RECORDING_STOPPED"
    case recordingFailed = "RECORDING_FAILED"
    case cameraSwitched = "CAMERA_SWITCHED"
    case sceneChanged = "SCENE_CHANGED"
    case chatStopped = "CHAT_STOPPED"
    /// 熱と電池に効く機能を使い始めた・使い終えた。`detail` はその名前。何が動いていて熱くなったかを、後から引くため。
    case featureOn = "FEATURE_ON"
    case featureOff = "FEATURE_OFF"
    case error = "ERROR"
}

/// 起きたこと。`detail` は原因の名前など短い語だけ。
public struct SessionMark: Codable, Equatable, Sendable {
    public var atMs: Int64
    public var kind: MarkKind
    public var detail: String

    public init(atMs: Int64, kind: MarkKind, detail: String = "") {
        self.atMs = atMs
        self.kind = kind
        self.detail = detail
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(atMs: try c.value(.atMs), kind: try c.value(.kind), detail: try c.value(.detail, or: ""))
    }
}

extension SessionMark {
    /// 残してよい形にする。記録は人に見せるもの。例外の文などに混ざった URL（鍵が入っていることがある）を残さない。
    public func forRecord() -> SessionMark {
        SessionMark(atMs: atMs, kind: kind, detail: String(detail.prefix(1_000).replacing(/\S*:\/\/\S*/, with: "***").prefix(80)))
    }
}

extension MetricSample {
    /// 残せる形にする。JSON もデータベースも、NaN・無限大を書けない。測れなかった値として扱う。
    public func forRecord() -> MetricSample {
        func valid(_ value: Float?) -> Float? { value.flatMap { $0.isFinite ? $0 : nil } }
        var sample = self
        sample.encodedFps = valid(encodedFps) ?? 0
        sample.headroom = valid(headroom)
        sample.batteryC = valid(batteryC)
        sample.cpuPercent = valid(cpuPercent)
        return sample
    }
}

/// 配信後のまとめ画面に出す数字。
public struct SessionSummary: Codable, Equatable, Sendable {
    public var header: SessionHeader
    public var durationMs: Int64
    public var sampleCount: Int64
    public var averageKbps: Int
    public var averageFps: Float
    public var disconnects: Int
    public var disconnectedMs: Int64
    public var droppedByEncoder: Int64
    public var droppedByNetwork: Int64
    public var maxBatteryC: Float?
    public var batteryPercentUsed: Int?
    /// SEVERE 以上だった時間。OS が熱の状態を返さない機種では nil（0 分と区別する）。
    public var severeMs: Int64?
    public var peakViewers: Int64?
    public var chatReceived: Int64

    public init(
        header: SessionHeader, durationMs: Int64, sampleCount: Int64, averageKbps: Int, averageFps: Float, disconnects: Int,
        disconnectedMs: Int64, droppedByEncoder: Int64, droppedByNetwork: Int64, maxBatteryC: Float?, batteryPercentUsed: Int?,
        severeMs: Int64?, peakViewers: Int64?, chatReceived: Int64
    ) {
        self.header = header
        self.durationMs = durationMs
        self.sampleCount = sampleCount
        self.averageKbps = averageKbps
        self.averageFps = averageFps
        self.disconnects = disconnects
        self.disconnectedMs = disconnectedMs
        self.droppedByEncoder = droppedByEncoder
        self.droppedByNetwork = droppedByNetwork
        self.maxBatteryC = maxBatteryC
        self.batteryPercentUsed = batteryPercentUsed
        self.severeMs = severeMs
        self.peakViewers = peakViewers
        self.chatReceived = chatReceived
    }
}

/// 配信1回の記録。
///
/// - 1行に1つの `LogRecord` を JSON で足していく（JSON Lines）。24時間で約9万行になるので、**全部をメモリに持たない**
/// - 途中で落ちても、それまでの行は読める。最後の行が途中で切れていたら、その行だけ捨てる
/// - 書けない（空き容量が無い など）ときは黙って止まり、配信を止めない。`isHealthy` が false になる
/// - どのスレッドから呼んでもよく、呼んだスレッドでファイルに書かない
public protocol SessionLog: AnyObject, Sendable {
    var header: SessionHeader { get }

    var isHealthy: Bool { get }

    func append(_ sample: MetricSample)

    func mark(_ mark: SessionMark)

    /// ここまでのまとめ。配信中にも呼べる。
    func summary() async -> SessionSummary

    /// 残りを書き終えて閉じる。以後の `append`・`mark` は無視する。
    @discardableResult
    func finish() async -> SessionSummary

    /// 1つの JSON（`{"header":…,"summary":…,"records":[…]}`）にして `file` に書き出す。既にあれば置き換える。
    func export(to file: URL) async throws
}
