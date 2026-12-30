/// 配信中の入力と自動制御の結果から、配信1回ぶんの `SessionOutcome` を作る。純粋な計算で、使うメモリは配信の長さによらない。
///
/// 自動制御に渡した入力を、返ってきた状態と一緒にそのまま `accept` に渡し、終わったら `finish` を呼ぶ。
public struct OutcomeRecorder: Sendable {
    private static let bucketKbps = 50
    private static let maxKbps = 100_000
    private static let maxGapMs: Int64 = 5_000

    /// これ以下の送信待ちの増え方は、キーフレームの大きさによる揺れとみなす。
    private static let quietQueueMs: Int64 = 300

    private let startedAtMs: Int64
    private let startedAtEpochMs: Int64
    private let target: QualityTarget
    private let charging: Bool

    private var startBatteryC: Float?
    private var maxBatteryC: Float?
    private var batteryCAtSevere: Float?
    private var severeSeen = false
    private var maxLevel = ThermalLevel.normal
    private var secondsToLevel: [ThermalLevel: Int64] = [:]
    /// 使い始めた順。
    private var networks: [(kind: NetworkKind, tally: NetworkTally)] = []
    private var congestionSeen = false
    private var lastKbps: Int?
    private var lastNetwork: NetworkInput?

    /// `startedAtMs` は入力の `atMs` と同じ時計。
    public init(startedAtMs: Int64, startedAtEpochMs: Int64, target: QualityTarget, charging: Bool = false) {
        self.startedAtMs = startedAtMs
        self.startedAtEpochMs = startedAtEpochMs
        self.target = target
        self.charging = charging
    }

    /// `network` はいま使っている回線。分からなければ nil（その間は学ばない）。
    public mutating func accept(_ input: ControlInput, state: QualityState, network: NetworkKind?) {
        noteLevel(input.atMs, state.thermalLevel)
        switch input {
        case .thermal(let input): accept(thermal: input)
        case .network(let input): accept(network: input, state, network)
        case .tick: break
        }
    }

    /// `sceneId`・`effects` は、いちばん長く使った場面と効果。
    public func finish(atMs: Int64, sceneId: String? = nil, effects: EffectSettings = EffectSettings()) -> SessionOutcome {
        SessionOutcome(
            startedAtEpochMs: startedAtEpochMs,
            durationSec: secondsSinceStart(atMs),
            target: target,
            startBatteryC: startBatteryC,
            maxBatteryC: maxBatteryC,
            charging: charging,
            maxThermalLevel: maxLevel,
            secondsToLevel: secondsToLevel,
            batteryCAtSevere: batteryCAtSevere,
            networks: networks.compactMap { $0.tally.outcome($0.kind) },
            sceneId: sceneId,
            effects: effects
        )
    }

    private mutating func noteLevel(_ atMs: Int64, _ level: ThermalLevel) {
        guard level != .normal, secondsToLevel[level] == nil else { return }
        secondsToLevel[level] = secondsSinceStart(atMs)
        maxLevel = max(maxLevel, level)
    }

    private mutating func accept(thermal input: ThermalInput) {
        let battery = input.batteryC.flatMap { $0.isFinite ? $0 : nil }
        if let battery {
            startBatteryC = startBatteryC ?? battery
            maxBatteryC = max(maxBatteryC ?? battery, battery)
        }
        // 初めて severe に届いたときの温度だけが、落とし始めの手がかりになる。そのとき測れていなければ、あとの値で埋めない。
        if !severeSeen, let status = input.status, status >= .severe {
            severeSeen = true
            batteryCAtSevere = battery
        }
    }

    private mutating func accept(network input: NetworkInput, _ state: QualityState, _ kind: NetworkKind?) {
        let previous = lastNetwork
        lastNetwork = input
        let before = lastKbps
        lastKbps = state.videoBitrateKbps
        // 熱で解像度を落としている間は、送る量が少ないだけで、回線の力は分からない。
        let heatLimited = state.resolution < target.resolution
        if !heatLimited, let before, state.videoBitrateKbps < before { congestionSeen = true }
        guard let previous, input.connected, previous.connected, let kind else { return }

        let index = networks.firstIndex { $0.kind == kind } ?? networks.endIndex
        if index == networks.endIndex { networks.append((kind, NetworkTally())) }
        networks[index].tally.elapsedMs += min(max(input.atMs &- previous.atMs, 0), Self.maxGapMs)
        // 低い値から始めて上げていく途中も、回線の力ではない（学ぶと、低いまま抜け出せなくなる）。
        let probing = !congestionSeen && state.videoBitrateKbps < target.videoBitrateKbps
        let growing = input.queuedMs > previous.queuedMs && input.queuedMs > Self.quietQueueMs
        if !heatLimited && !probing && !growing { networks[index].tally.add(input.sentKbps) }
    }

    private func secondsSinceStart(_ atMs: Int64) -> Int64 {
        max(atMs &- startedAtMs, 0) / 1_000
    }

    /// 送れた量の度数。24時間でも大きさが変わらない。
    private struct NetworkTally {
        var elapsedMs: Int64 = 0
        private var counts = [Int](repeating: 0, count: OutcomeRecorder.maxKbps / OutcomeRecorder.bucketKbps + 1)
        private var total = 0

        mutating func add(_ kbps: Int) {
            counts[min(max(kbps, 0), OutcomeRecorder.maxKbps) / OutcomeRecorder.bucketKbps] += 1
            total += 1
        }

        func outcome(_ kind: NetworkKind) -> NetworkOutcome? {
            // 低い方から10%の順位。
            let rank = (total + 9) / 10
            var seen = 0
            for (bucket, count) in counts.enumerated() where total > 0 {
                seen += count
                if seen >= rank {
                    return NetworkOutcome(
                        kind: kind,
                        seconds: elapsedMs / 1_000,
                        sustainedKbps: bucket * OutcomeRecorder.bucketKbps
                    )
                }
            }
            return nil
        }
    }
}
