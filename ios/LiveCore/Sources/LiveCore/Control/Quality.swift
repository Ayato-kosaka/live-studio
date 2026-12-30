/// 配信の解像度。縦配信では `shortSide` が幅になる。480p の長辺は、符号化器が扱いやすい16の倍数にそろえる。
public enum Resolution: String, Codable, Sendable, OrderedCase {
    case p480 = "P480"
    case p720 = "P720"
    case p1080 = "P1080"
    case p1440 = "P1440"

    public var shortSide: Int {
        switch self {
        case .p480: 480
        case .p720: 720
        case .p1080: 1080
        case .p1440: 1440
        }
    }

    public var longSide: Int {
        switch self {
        case .p480: 848
        case .p720: 1280
        case .p1080: 1920
        case .p1440: 2560
        }
    }
}

/// 熱の段階（仕様4章）。
public enum ThermalLevel: String, Codable, Sendable, OrderedCase, CodingKeyRepresentable {
    case normal = "NORMAL"
    case warm = "WARM"
    case hot = "HOT"
    case critical = "CRITICAL"
}

/// 美肌に使ってよい処理の上限。利用者の設定より強くはしない。
public enum BeautyCap: String, Codable, Sendable, OrderedCase {
    case off = "OFF"
    case light = "LIGHT"
    case full = "FULL"
}

/// 画面のプレビュー。`off` でも配信の映像は出続ける。
public enum PreviewMode: String, Codable, Sendable, OrderedCase {
    case off = "OFF"
    case reduced = "REDUCED"
    case full = "FULL"
}

/// 何のために画質を下げているか。画面の知らせと記録に使う。
public enum QualityLimit: String, Codable, Sendable, OrderedCase {
    case thermal = "THERMAL"
    case network = "NETWORK"
}

/// 利用者が選んだ（または調整が提案した）画質。自動制御は、これより上げない。
public struct QualityTarget: Codable, Equatable, Sendable {
    public let resolution: Resolution
    public let fps: Int
    public let videoBitrateKbps: Int

    /// 仕様2章の既定（1080p・30fps・6Mbps）。
    public init() {
        resolution = .p1080
        fps = 30
        videoBitrateKbps = 6_000
    }

    public init(resolution: Resolution = .p1080, fps: Int = 30, videoBitrateKbps: Int = 6_000) throws {
        try require((QualityConfig.floorFps...60).contains(fps), "コマ数は \(QualityConfig.floorFps)〜60")
        try require(videoBitrateKbps > 0, "ビットレートは1以上")
        self.init(safeResolution: resolution, fps: fps, videoBitrateKbps: videoBitrateKbps)
    }

    /// 範囲の中だと分かっている値から作る。
    init(safeResolution: Resolution, fps: Int, videoBitrateKbps: Int) {
        resolution = safeResolution
        self.fps = fps
        self.videoBitrateKbps = videoBitrateKbps
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = QualityTarget()
        try self.init(
            resolution: c.value(.resolution, or: base.resolution),
            fps: c.value(.fps, or: base.fps),
            videoBitrateKbps: c.value(.videoBitrateKbps, or: base.videoBitrateKbps)
        )
    }
}

/// 熱の段階の境目。上がる側の値で、下がる側は `hysteresisC`・`hysteresisHeadroom` だけ低い。
/// **値はどれも仮。実機の測定で決め直す。** 端末ごとの調整（仕様5章）はここを差し替える。
public struct ThermalThresholds: Codable, Equatable, Sendable {
    public let warmBatteryC: Float
    public let hotBatteryC: Float
    public let criticalBatteryC: Float
    public let hysteresisC: Float
    /// OS の熱の予測値。1.0 が SEVERE の境目。
    public let warmHeadroom: Float
    public let hotHeadroom: Float
    public let criticalHeadroom: Float
    public let hysteresisHeadroom: Float

    public init() {
        warmBatteryC = 39
        hotBatteryC = 42
        criticalBatteryC = 45
        hysteresisC = 1.5
        warmHeadroom = 0.75
        hotHeadroom = 0.9
        criticalHeadroom = 1.0
        hysteresisHeadroom = 0.1
    }

    public init(
        warmBatteryC: Float = 39,
        hotBatteryC: Float = 42,
        criticalBatteryC: Float = 45,
        hysteresisC: Float = 1.5,
        warmHeadroom: Float = 0.75,
        hotHeadroom: Float = 0.9,
        criticalHeadroom: Float = 1.0,
        hysteresisHeadroom: Float = 0.1
    ) throws {
        try require(warmBatteryC < hotBatteryC && hotBatteryC < criticalBatteryC, "電池の温度の境目は、段の順に大きくする")
        try require(warmHeadroom < hotHeadroom && hotHeadroom < criticalHeadroom, "予測の境目は、段の順に大きくする")
        try require(hysteresisC > 0 && hysteresisHeadroom > 0, "戻す側の差は0より大きくする")
        self.warmBatteryC = warmBatteryC
        self.hotBatteryC = hotBatteryC
        self.criticalBatteryC = criticalBatteryC
        self.hysteresisC = hysteresisC
        self.warmHeadroom = warmHeadroom
        self.hotHeadroom = hotHeadroom
        self.criticalHeadroom = criticalHeadroom
        self.hysteresisHeadroom = hysteresisHeadroom
    }

    /// 電池の温度の境目を、全部同じだけ下げる。
    func loweringBattery(by down: Float) -> ThermalThresholds {
        ThermalThresholds(lowering: self, by: down)
    }

    private init(lowering base: ThermalThresholds, by down: Float) {
        warmBatteryC = base.warmBatteryC - down
        hotBatteryC = base.hotBatteryC - down
        criticalBatteryC = base.criticalBatteryC - down
        hysteresisC = base.hysteresisC
        warmHeadroom = base.warmHeadroom
        hotHeadroom = base.hotHeadroom
        criticalHeadroom = base.criticalHeadroom
        hysteresisHeadroom = base.hysteresisHeadroom
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = ThermalThresholds()
        try self.init(
            warmBatteryC: c.value(.warmBatteryC, or: base.warmBatteryC),
            hotBatteryC: c.value(.hotBatteryC, or: base.hotBatteryC),
            criticalBatteryC: c.value(.criticalBatteryC, or: base.criticalBatteryC),
            hysteresisC: c.value(.hysteresisC, or: base.hysteresisC),
            warmHeadroom: c.value(.warmHeadroom, or: base.warmHeadroom),
            hotHeadroom: c.value(.hotHeadroom, or: base.hotHeadroom),
            criticalHeadroom: c.value(.criticalHeadroom, or: base.criticalHeadroom),
            hysteresisHeadroom: c.value(.hysteresisHeadroom, or: base.hysteresisHeadroom)
        )
    }
}

/// 自動制御の設定。配信の開始時に決め、途中では変えない。
public struct QualityConfig: Codable, Equatable, Sendable {
    /// コマ数の下限（仕様4章）。
    public static let floorFps = 15
    public static let maxWidgetFps = 15

    public let target: QualityTarget
    /// 回線の実績から決めた、最初のビットレート。`target` を超えない。
    public let startBitrateKbps: Int
    /// ここまで下げても送信待ちが減らなければ、コマ数を落とす。
    public let minBitrateKbps: Int
    /// 端末に負荷が無いときの、ウィジェットの更新頻度。
    public let widgetFps: Int
    public let thermal: ThermalThresholds
    /// 1段戻すのに要る、安定の続いた時間。
    public let recoveryStableMs: Int64

    public init() {
        target = QualityTarget()
        startBitrateKbps = target.videoBitrateKbps
        minBitrateKbps = 1_000
        widgetFps = 15
        thermal = ThermalThresholds()
        recoveryStableMs = 60_000
    }

    /// `startBitrateKbps` を省くと、`target` のビットレートから始める。
    public init(
        target: QualityTarget = QualityTarget(),
        startBitrateKbps: Int? = nil,
        minBitrateKbps: Int = 1_000,
        widgetFps: Int = 15,
        thermal: ThermalThresholds = ThermalThresholds(),
        recoveryStableMs: Int64 = 60_000
    ) throws {
        let start = startBitrateKbps ?? target.videoBitrateKbps
        try require(minBitrateKbps >= 1 && minBitrateKbps <= target.videoBitrateKbps, "ビットレートの下限が選んだ画質を超えている")
        try require(start >= minBitrateKbps && start <= target.videoBitrateKbps, "最初のビットレートが下限と選んだ画質のあいだに無い")
        try require((1...Self.maxWidgetFps).contains(widgetFps), "ウィジェットの更新は毎秒1〜\(Self.maxWidgetFps)回")
        try require(recoveryStableMs >= 60_000, "回復は安定が60秒続いてから（仕様4章）")
        self.target = target
        self.startBitrateKbps = start
        self.minBitrateKbps = minBitrateKbps
        self.widgetFps = widgetFps
        self.thermal = thermal
        self.recoveryStableMs = recoveryStableMs
    }

    /// 範囲の中だと分かっている値から作る。
    init(safeTarget: QualityTarget, startBitrateKbps: Int, minBitrateKbps: Int, widgetFps: Int, thermal: ThermalThresholds) {
        target = safeTarget
        self.startBitrateKbps = startBitrateKbps
        self.minBitrateKbps = minBitrateKbps
        self.widgetFps = widgetFps
        self.thermal = thermal
        recoveryStableMs = 60_000
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = QualityConfig()
        try self.init(
            target: c.value(.target, or: base.target),
            startBitrateKbps: c.decodeIfPresent(Int.self, forKey: .startBitrateKbps),
            minBitrateKbps: c.value(.minBitrateKbps, or: base.minBitrateKbps),
            widgetFps: c.value(.widgetFps, or: base.widgetFps),
            thermal: c.value(.thermal, or: base.thermal),
            recoveryStableMs: c.value(.recoveryStableMs, or: base.recoveryStableMs)
        )
    }
}

/// いま使ってよい画質。`resolution` が変わると符号化器の作り直しになる。それ以外は配信を止めずに変えられる。
public struct QualityState: Codable, Equatable, Sendable {
    public var thermalLevel: ThermalLevel
    public var resolution: Resolution
    public var fps: Int
    public var videoBitrateKbps: Int
    /// 0 なら最後の絵のまま止める（消さない）。
    public var widgetFps: Int
    public var beauty: BeautyCap
    public var preview: PreviewMode
    /// 何も下げていなければ空。
    public var limits: Set<QualityLimit>

    public init(
        thermalLevel: ThermalLevel,
        resolution: Resolution,
        fps: Int,
        videoBitrateKbps: Int,
        widgetFps: Int,
        beauty: BeautyCap,
        preview: PreviewMode,
        limits: Set<QualityLimit> = []
    ) {
        self.thermalLevel = thermalLevel
        self.resolution = resolution
        self.fps = fps
        self.videoBitrateKbps = videoBitrateKbps
        self.widgetFps = widgetFps
        self.beauty = beauty
        self.preview = preview
        self.limits = limits
    }

    private enum CodingKeys: String, CodingKey {
        case thermalLevel, resolution, fps, videoBitrateKbps, widgetFps, beauty, preview, limits
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            thermalLevel: try c.value(.thermalLevel),
            resolution: try c.value(.resolution),
            fps: try c.value(.fps),
            videoBitrateKbps: try c.value(.videoBitrateKbps),
            widgetFps: try c.value(.widgetFps),
            beauty: try c.value(.beauty),
            preview: try c.value(.preview),
            limits: try c.value(.limits, or: [])
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(thermalLevel, forKey: .thermalLevel)
        try c.encode(resolution, forKey: .resolution)
        try c.encode(fps, forKey: .fps)
        try c.encode(videoBitrateKbps, forKey: .videoBitrateKbps)
        try c.encode(widgetFps, forKey: .widgetFps)
        try c.encode(beauty, forKey: .beauty)
        try c.encode(preview, forKey: .preview)
        // 集まりの並びは実行ごとに変わるので、いつも同じ順で書く。
        try c.encode(limits.sorted(), forKey: .limits)
    }
}
