/// 遠隔から止められる機能（F-16）。止めても配信そのものは続けられるものだけを並べる
/// （送信・カメラ・自動制御を止める口は作らない）。
public enum Feature: String, Codable, Sendable, OrderedCase {
    case dualCamera = "DUAL_CAMERA"
    case beauty = "BEAUTY"
    case widget = "WIDGET"
    case bgm = "BGM"
    case recording = "RECORDING"
    case chat = "CHAT"
    case chatModeration = "CHAT_MODERATION"
    case broadcastApi = "BROADCAST_API"
    case personalization = "PERSONALIZATION"
    /// H.265 で送る。切ると H.264。
    case hevc = "HEVC"
    case externalCamera = "EXTERNAL_CAMERA"
    case screenShare = "SCREEN_SHARE"
    case captions = "CAPTIONS"
    /// 別の端末からの操作。
    case companion = "COMPANION"
    /// 動画の貼付・再生リスト・オープニング。
    case playlist = "PLAYLIST"
    /// GIF・文字の動き・感情の効果。
    case motion = "MOTION"
    case commentOverlay = "COMMENT_OVERLAY"
    case noiseReduction = "NOISE_REDUCTION"
    /// 30秒・60秒の遅延。
    case streamDelay = "STREAM_DELAY"
    /// 配信中の広告の操作。
    case ads = "ADS"
    /// ログイン無しで、動画の URL からコメントを読む。
    case publicChat = "PUBLIC_CHAT"
    /// 映像の上に描く線。
    case drawing = "DRAWING"
    case qr = "QR"
    /// ピント・明るさ・ISO・シャッター・色を手で決める。止めると、全部自動。
    case manualCamera = "MANUAL_CAMERA"
    /// 1080p・30コマより上。止めると、そこまでに収める。
    case highQuality = "HIGH_QUALITY"
    /// 端末のマイクの代わりに使うマイク。止めると、OS が選ぶ。
    case externalMic = "EXTERNAL_MIC"
}

public enum Platform: String, Codable, Sendable {
    case android = "ANDROID"
    case ios = "IOS"
}

/// 止めるかどうかを決めるための、この端末の情報。
public struct RemoteContext: Codable, Equatable, Sendable {
    public let platform: Platform
    /// 例 `1.4.0`。
    public let appVersion: String
    /// 例 `SM-A566B`・`iPhone12,3`。
    public let deviceModel: String
    /// Android は API の番号、iOS は版の頭の数。
    public let osMajor: Int

    public init(platform: Platform = .ios, appVersion: String, deviceModel: String, osMajor: Int) {
        self.platform = platform
        self.appVersion = appVersion
        self.deviceModel = deviceModel
        self.osMajor = osMajor
    }
}

/// 遠隔の設定を読んだ結果。**配信を始める前に1回だけ**作り、配信中は変えない（途中で画質や機能が勝手に変わるのを防ぐ）。
public struct RemoteDecision: Codable, Equatable, Sendable {
    /// この設定の名前。記録に残し、どの設定で起きたことかを後から引く。設定が無ければ nil。
    public let revision: String?
    public let disabled: Set<Feature>
    public let thermal: ThermalThresholds
    /// ウィジェットの更新頻度の上限。
    public let widgetFps: Int
    /// この1台が1日に使ってよい YouTube の割り当て（単位）。
    public let quotaPerDevice: Int
    /// 範囲の外などで捨てた項目の名前。記録に残して、設定の間違いに気付けるようにする。
    public let ignored: [String]

    public init(
        revision: String? = nil,
        disabled: Set<Feature> = [],
        thermal: ThermalThresholds = ThermalThresholds(),
        widgetFps: Int = QualityConfig.maxWidgetFps,
        quotaPerDevice: Int = DailyQuotaLedger.defaultDailyLimit,
        ignored: [String] = []
    ) {
        self.revision = revision
        self.disabled = disabled
        self.thermal = thermal
        self.widgetFps = widgetFps
        self.quotaPerDevice = quotaPerDevice
        self.ignored = ignored
    }

    private enum CodingKeys: String, CodingKey {
        case revision, disabled, thermal, widgetFps, quotaPerDevice, ignored
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            revision: try c.decodeIfPresent(String.self, forKey: .revision),
            disabled: try c.value(.disabled, or: []),
            thermal: try c.value(.thermal, or: ThermalThresholds()),
            widgetFps: try c.value(.widgetFps, or: QualityConfig.maxWidgetFps),
            quotaPerDevice: try c.value(.quotaPerDevice, or: DailyQuotaLedger.defaultDailyLimit),
            ignored: try c.value(.ignored, or: [])
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(revision, forKey: .revision)
        try c.encode(disabled.sorted(), forKey: .disabled)
        try c.encode(thermal, forKey: .thermal)
        try c.encode(widgetFps, forKey: .widgetFps)
        try c.encode(quotaPerDevice, forKey: .quotaPerDevice)
        try c.encode(ignored, forKey: .ignored)
    }

    public func allows(_ feature: Feature) -> Bool { !disabled.contains(feature) }
}
