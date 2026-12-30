public enum NetworkKind: String, Codable, Sendable, CaseIterable {
    case wifi = "WIFI"
    case cellular = "CELLULAR"
    case other = "OTHER"
}

/// 配信1回ぶんの、学ぶ材料。場所・Wi-Fi の名前・コメントは入れない。
public struct SessionOutcome: Codable, Equatable, Sendable {
    public var startedAtEpochMs: Int64
    public var durationSec: Int64
    /// 始めたときの画質。
    public var target: QualityTarget
    public var startBatteryC: Float?
    public var maxBatteryC: Float?
    public var charging: Bool
    public var maxThermalLevel: ThermalLevel
    /// 始めてから各段に初めて届くまでの秒。届かなかった段は入れない。
    public var secondsToLevel: [ThermalLevel: Int64]
    /// OS の熱の状態が SEVERE に届いたときの電池の温度。落とし始めの温度を早めるのに使う。
    public var batteryCAtSevere: Float?
    /// 使った回線ごとの実績。
    public var networks: [NetworkOutcome]
    public var sceneId: String?
    public var effects: EffectSettings

    public init(
        startedAtEpochMs: Int64,
        durationSec: Int64,
        target: QualityTarget,
        startBatteryC: Float? = nil,
        maxBatteryC: Float? = nil,
        charging: Bool = false,
        maxThermalLevel: ThermalLevel = .normal,
        secondsToLevel: [ThermalLevel: Int64] = [:],
        batteryCAtSevere: Float? = nil,
        networks: [NetworkOutcome] = [],
        sceneId: String? = nil,
        effects: EffectSettings = EffectSettings()
    ) {
        self.startedAtEpochMs = startedAtEpochMs
        self.durationSec = durationSec
        self.target = target
        self.startBatteryC = startBatteryC
        self.maxBatteryC = maxBatteryC
        self.charging = charging
        self.maxThermalLevel = maxThermalLevel
        self.secondsToLevel = secondsToLevel
        self.batteryCAtSevere = batteryCAtSevere
        self.networks = networks
        self.sceneId = sceneId
        self.effects = effects
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            startedAtEpochMs: try c.value(.startedAtEpochMs),
            durationSec: try c.value(.durationSec),
            target: try c.value(.target),
            startBatteryC: try c.decodeIfPresent(Float.self, forKey: .startBatteryC),
            maxBatteryC: try c.decodeIfPresent(Float.self, forKey: .maxBatteryC),
            charging: try c.value(.charging, or: false),
            maxThermalLevel: try c.value(.maxThermalLevel, or: .normal),
            secondsToLevel: try c.value(.secondsToLevel, or: [:]),
            batteryCAtSevere: try c.decodeIfPresent(Float.self, forKey: .batteryCAtSevere),
            networks: try c.value(.networks, or: []),
            sceneId: try c.decodeIfPresent(String.self, forKey: .sceneId),
            effects: try c.value(.effects, or: EffectSettings())
        )
    }
}

public struct NetworkOutcome: Codable, Equatable, Sendable {
    public var kind: NetworkKind
    public var seconds: Int64
    /// 送信待ちが増えずに送れたビットレートの、低い方から10%の値。
    public var sustainedKbps: Int

    public init(kind: NetworkKind, seconds: Int64, sustainedKbps: Int) {
        self.kind = kind
        self.seconds = seconds
        self.sustainedKbps = sustainedKbps
    }
}

/// 端末の中だけに持つ学習の結果（F-13・仕様5章）。外へ送らない。
public struct StreamProfile: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maxOutcomes = 50

    public var version: Int
    /// 切ると `Personalizer.suggest` は利用者の設定をそのまま返す。学ぶのも止める。
    public var enabled: Bool
    /// 新しい順。`maxOutcomes` 件まで。
    public var outcomes: [SessionOutcome]

    public init(version: Int = StreamProfile.currentVersion, enabled: Bool = true, outcomes: [SessionOutcome] = []) {
        self.version = version
        self.enabled = enabled
        self.outcomes = outcomes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            version: try c.value(.version, or: Self.currentVersion),
            enabled: try c.value(.enabled, or: true),
            outcomes: try c.value(.outcomes, or: [])
        )
    }
}

/// 配信を始める直前の状況。
public struct StartContext: Codable, Equatable, Sendable {
    public var network: NetworkKind
    public var batteryC: Float?
    public var charging: Bool
    /// 利用者が設定で選んだ画質。提案はこれを超えない。
    public var userTarget: QualityTarget

    public init(network: NetworkKind, batteryC: Float? = nil, charging: Bool = false, userTarget: QualityTarget = QualityTarget()) {
        self.network = network
        self.batteryC = batteryC
        self.charging = charging
        self.userTarget = userTarget
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            network: try c.value(.network),
            batteryC: try c.decodeIfPresent(Float.self, forKey: .batteryC),
            charging: try c.value(.charging, or: false),
            userTarget: try c.value(.userTarget, or: QualityTarget())
        )
    }
}

public enum SuggestionReason: String, Codable, Sendable, OrderedCase {
    case heatHistory = "HEAT_HISTORY"
    case networkHistory = "NETWORK_HISTORY"
    case usage = "USAGE"
}

/// 次の配信の初期値。
public struct StartSuggestion: Codable, Equatable, Sendable {
    public var config: QualityConfig
    /// よく使う場面・効果。履歴が足りなければ nil。
    public var sceneId: String?
    public var effects: EffectSettings?
    /// 利用者の設定から変えた理由。変えていなければ空。
    public var reasons: Set<SuggestionReason>

    public init(
        config: QualityConfig,
        sceneId: String? = nil,
        effects: EffectSettings? = nil,
        reasons: Set<SuggestionReason> = []
    ) {
        self.config = config
        self.sceneId = sceneId
        self.effects = effects
        self.reasons = reasons
    }

    private enum CodingKeys: String, CodingKey {
        case config, sceneId, effects, reasons
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            config: try c.value(.config),
            sceneId: try c.decodeIfPresent(String.self, forKey: .sceneId),
            effects: try c.decodeIfPresent(EffectSettings.self, forKey: .effects),
            reasons: try c.value(.reasons, or: [])
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(config, forKey: .config)
        try c.encodeIfPresent(sceneId, forKey: .sceneId)
        try c.encodeIfPresent(effects, forKey: .effects)
        // 集まりの並びは実行ごとに変わるので、いつも同じ順で書く。
        try c.encode(reasons.sorted(), forKey: .reasons)
    }
}

/// 使う人に合わせた調整。純粋な計算で、同じ入力に同じ結果を返す（両 OS で `testdata/profile/` の同じ JSON を通す）。
public protocol Personalizer: Sendable {
    /// 履歴が無い・調整が切られているときは、利用者の設定のままを返す。
    func suggest(profile: StreamProfile, context: StartContext) -> StartSuggestion

    /// 配信1回ぶんを学んだ新しい結果を返す。短すぎる配信（例: 試し撮り）は学ばない。
    func learn(profile: StreamProfile, outcome: SessionOutcome) -> StreamProfile
}

/// 学習の結果の置き場。壊れていて読めないときは、初期状態を返して作り直す（配信を始められなくしない）。
public protocol ProfileStore: Sendable {
    func load() async -> StreamProfile

    /// 途中で落ちても前の内容が残るように、別のファイルに書いてから置き換える。
    func save(_ profile: StreamProfile) async throws

    /// 初期化。履歴を消し、`StreamProfile.enabled` は残す。
    func reset() async throws
}
