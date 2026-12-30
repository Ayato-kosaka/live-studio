/// `QualityController` の実装。熱（`ThermalGovernor`）と回線（`NetworkGovernor`）を別々に決め、欄ごとに低い方を採る。
///
/// 配信を始める前にいまの熱を1回 `accept` してから `state` で符号化器を作ると、熱い端末で始めた直後の作り直しを避けられる。
public struct DefaultQualityController: QualityController, Sendable {
    public let config: QualityConfig
    public private(set) var state: QualityState

    private var thermal: ThermalGovernor
    private var network: NetworkGovernor
    private var nowMs = Int64.min

    public init(config: QualityConfig) {
        self.config = config
        thermal = ThermalGovernor(config: config)
        network = NetworkGovernor(config: config)
        state = Self.combine(config, thermal, network)
    }

    @discardableResult
    public mutating func accept(_ input: ControlInput) -> QualityState {
        // 時刻が戻った入力でも落とさない（配信を止めない）。戻った分は、時間が進んでいないものとして扱う。
        nowMs = max(nowMs, input.atMs)
        switch input {
        case .thermal(let input):
            thermal.accept(input, at: nowMs)
        case .network(let input):
            thermal.advance(to: nowMs)
            let allowed = Allowed(config, at: thermal.step)
            network.accept(input, at: nowMs, thermalKbps: allowed.videoBitrateKbps, thermalFps: allowed.fps)
        case .tick:
            thermal.advance(to: nowMs)
        }
        state = Self.combine(config, thermal, network)
        return state
    }

    private static func combine(_ config: QualityConfig, _ thermal: ThermalGovernor, _ network: NetworkGovernor) -> QualityState {
        let heat = Allowed(config, at: thermal.step)
        let target = config.target
        var limits: Set<QualityLimit> = []
        if heat != Allowed(config, at: .normal) { limits.insert(.thermal) }
        if network.bitrateKbps < target.videoBitrateKbps || network.fps < target.fps { limits.insert(.network) }
        return QualityState(
            thermalLevel: thermal.step.level,
            resolution: heat.resolution,
            fps: min(heat.fps, network.fps),
            videoBitrateKbps: min(heat.videoBitrateKbps, network.bitrateKbps),
            widgetFps: heat.widgetFps,
            beauty: heat.beauty,
            preview: heat.preview,
            limits: limits
        )
    }
}

/// 熱の段が許している画質。
private struct Allowed: Equatable {
    let resolution: Resolution
    let fps: Int
    let videoBitrateKbps: Int
    let widgetFps: Int
    let beauty: BeautyCap
    let preview: PreviewMode

    init(_ config: QualityConfig, at step: ThermalStep) {
        let target = config.target
        resolution = min(target.resolution, step.resolution)
        fps = min(target.fps, step.fps)
        // 解像度を落としたら、その大きさに要らないビットレートも落とす（送信も熱の元）。利用者が選んだ解像度のままなら触らない。
        videoBitrateKbps = resolution < target.resolution
            ? max(min(target.videoBitrateKbps, Self.sufficientKbps(resolution)), config.minBitrateKbps)
            : target.videoBitrateKbps
        widgetFps = min(config.widgetFps, step.widgetFps)
        beauty = step.beauty
        preview = step.preview
    }

    private static func sufficientKbps(_ resolution: Resolution) -> Int {
        switch resolution {
        case .p1440: .max
        case .p1080: 9_000
        case .p720: 4_000
        case .p480: 1_500
        }
    }
}
