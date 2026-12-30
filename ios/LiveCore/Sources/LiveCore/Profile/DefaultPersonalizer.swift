/// `Personalizer` の実装。
///
/// どの値も「実績＋**既定値どおりだった仮の2回**」の中央値で決める。履歴が1回なら必ず既定のまま、2回で半分だけ寄り、
/// 3回そろって初めて実績が主になる。中央値なので、異常な1回は値の大きさに関わらず結果をほとんど動かさない。
/// 使うのは新しい `recent` 回まで。古い季節・前の住まいの回線は忘れる。
public struct DefaultPersonalizer: Personalizer {
    /// 見る回数。
    static let recent = 10

    /// これより短い配信は試し撮りとみなし、学ばない。
    static let minLearnSec: Int64 = 300

    /// 場面と効果を提案するのに要る回数。
    static let minUsage = 3

    /// 1回の中でこれより短くしか使っていない回線は見ない。
    static let minNetworkSec: Int64 = 120
    static let priorCount = 2
    static let minKbps = 1_000
    static let kbpsFor1080p = 6_000
    static let kbpsFor720p = 4_000
    static let enoughCoolSec: Int64 = 1_800
    static let neverHotSec: Int64 = 7_200
    static let similarStartC: Float = 5

    /// OS の severe より、これだけ手前で hot に入りたい。
    static let hotBeforeSevereC: Float = 1
    static let maxShiftTenths = 50
    static let plausibleSevereC: ClosedRange<Float> = 30...60

    private let thresholds: ThermalThresholds
    private let widgetFps: Int

    /// `thresholds` は熱の境目の既定値、`widgetFps` はウィジェットの更新頻度の上限。どちらも遠隔の設定（`RemoteDecision`）から渡す。
    public init(thresholds: ThermalThresholds = ThermalThresholds(), widgetFps: Int = QualityConfig.maxWidgetFps) {
        self.thresholds = thresholds
        self.widgetFps = min(max(widgetFps, 1), QualityConfig.maxWidgetFps)
    }

    public func suggest(profile: StreamProfile, context: StartContext) -> StartSuggestion {
        let user = context.userTarget
        guard profile.enabled, !profile.outcomes.isEmpty else {
            return StartSuggestion(config: config(user, user.videoBitrateKbps, thresholds))
        }
        let outcomes = Self.newestFirst(profile.outcomes)
        let target = target(outcomes, context)
        let learned = thresholds(outcomes)
        let start = startKbps(outcomes, context.network, target)
        let usual = Array(outcomes.prefix(Self.recent))
        let scene = usual.count >= Self.minUsage ? Self.usualScene(usual) : nil
        let effects = usual.count >= Self.minUsage ? Self.usualEffects(usual) : nil

        var reasons: Set<SuggestionReason> = []
        if target != user || learned != thresholds { reasons.insert(.heatHistory) }
        let config = config(target, start, learned)
        if config.startBitrateKbps < target.videoBitrateKbps { reasons.insert(.networkHistory) }
        if scene != nil || effects?.isNeutral == false { reasons.insert(.usage) }
        return StartSuggestion(config: config, sceneId: scene, effects: effects, reasons: reasons)
    }

    public func learn(profile: StreamProfile, outcome: SessionOutcome) -> StreamProfile {
        guard profile.enabled, outcome.durationSec >= Self.minLearnSec else { return profile }
        // 同じ配信を2度渡されても（まとめ画面の開き直しなど）、1回ぶんとして数える。
        let others = profile.outcomes.filter { $0.startedAtEpochMs != outcome.startedAtEpochMs }
        var learned = profile
        learned.outcomes = Array(Self.newestFirst(others + [outcome]).prefix(StreamProfile.maxOutcomes))
        return learned
    }

    /// 新しい順。同じ時刻なら元の並びのまま（Swift の `sorted` は並びの保存を約束していないので、順番も比べる）。
    private static func newestFirst(_ outcomes: [SessionOutcome]) -> [SessionOutcome] {
        outcomes.enumerated()
            .sorted { ($1.element.startedAtEpochMs, $0.offset) < ($0.element.startedAtEpochMs, $1.offset) }
            .map(\.element)
    }

    private func config(_ target: QualityTarget, _ startKbps: Int, _ thermal: ThermalThresholds) -> QualityConfig {
        let least = min(Self.minKbps, target.videoBitrateKbps)
        return QualityConfig(
            safeTarget: target,
            startBitrateKbps: min(max(startKbps, least), target.videoBitrateKbps),
            minBitrateKbps: least,
            widgetFps: widgetFps,
            thermal: thermal
        )
    }

    /// 選んだ解像度で始めると30分もたずに hot になる端末・季節なら、最初から1段下げる（途中で画が切り替わるのを避ける）。
    /// 1440p は、1080p でももたなければ 720p まで下げる。
    ///
    /// 720p より下からは始めない。それでも熱ければ自動制御が落とす。720p の回ばかりになると 1080p の実績が
    /// 直近 `recent` 回から抜けていくので、しばらくすると 1080p を試し直す（下げたままにならない）。
    private func target(_ outcomes: [SessionOutcome], _ context: StartContext) -> QualityTarget {
        let alike = outcomes.filter { Self.isLike($0, context) }.prefix(Self.recent)
        var target = context.userTarget
        while let lighter = Self.lighter(target) {
            let seconds = alike.compactMap { Self.secondsUntilHot($0, target.resolution) }
            if Self.medianWithPrior(seconds, prior: Self.neverHotSec) >= Self.enoughCoolSec { return target }
            target = lighter
        }
        return target
    }

    private static func lighter(_ target: QualityTarget) -> QualityTarget? {
        let (resolution, enoughKbps): (Resolution, Int)
        switch target.resolution {
        case .p1440: (resolution, enoughKbps) = (.p1080, kbpsFor1080p)
        case .p1080: (resolution, enoughKbps) = (.p720, kbpsFor720p)
        case .p720, .p480: return nil
        }
        return QualityTarget(
            safeResolution: resolution,
            fps: min(target.fps, 30),
            videoBitrateKbps: min(target.videoBitrateKbps, enoughKbps)
        )
    }

    /// 充電の有無と、始めたときの電池の温度が近い回だけを比べる（冬の実績で夏を決めないため）。
    private static func isLike(_ outcome: SessionOutcome, _ context: StartContext) -> Bool {
        guard outcome.charging == context.charging else { return false }
        guard let then = outcome.startBatteryC, let now = context.batteryC else { return true }
        return abs(then - now) <= similarStartC
    }

    /// `resolution` で始めたら hot まで何秒もつか、の証拠。その回から何も言えなければ nil。
    private static func secondsUntilHot(_ outcome: SessionOutcome, _ resolution: Resolution) -> Int64? {
        let reached = outcome.secondsToLevel.filter { $0.key >= .hot }.values.min()
            ?? (outcome.maxThermalLevel >= .hot ? outcome.durationSec : nil)
        if let reached {
            // 軽い画質で熱くなったなら、重い画質ならもっと早い。逆に、軽い画質で熱くならなくても何も言えない。
            return outcome.target.resolution <= resolution ? min(max(reached, 0), neverHotSec) : nil
        }
        if outcome.target.resolution < resolution || outcome.durationSec < enoughCoolSec { return nil }
        return neverHotSec
    }

    /// OS が severe と言ったときの電池の温度が既定の見込みより低い端末では、境目を全部同じだけ下げる。上げることはしない。
    private func thresholds(_ outcomes: [SessionOutcome]) -> ThermalThresholds {
        let expected = Self.tenths(thresholds.hotBatteryC + Self.hotBeforeSevereC)
        let severe = outcomes
            .compactMap(\.batteryCAtSevere)
            .filter(Self.plausibleSevereC.contains)
            .prefix(Self.recent)
            .map { min(Self.tenths($0), expected) }
        let shift = min(max(expected - Self.medianWithPrior(severe, prior: expected), 0), Self.maxShiftTenths)
        if shift == 0 { return thresholds }
        return thresholds.loweringBattery(by: Float(shift) / 10)
    }

    private func startKbps(_ outcomes: [SessionOutcome], _ kind: NetworkKind, _ target: QualityTarget) -> Int {
        let most = target.videoBitrateKbps
        let sent = outcomes
            .compactMap { outcome -> Int? in
                // 同じ長さなら先に書いてある方。
                var longest: NetworkOutcome?
                for network in outcome.networks where network.kind == kind && network.sustainedKbps > 0 {
                    if network.seconds > (longest?.seconds ?? .min) { longest = network }
                }
                guard let longest, longest.seconds >= Self.minNetworkSec else { return nil }
                // その回の設定いっぱい（9割）まで送れていたなら、回線の限界はまだ見えていない。
                let unlimited = Double(longest.sustainedKbps) * 10 >= Double(outcome.target.videoBitrateKbps) * 9
                return unlimited ? max(longest.sustainedKbps, most) : longest.sustainedKbps
            }
            .prefix(Self.recent)
            .map { min($0, most) }
        let expected = Self.medianWithPrior(sent, prior: most)
        // 音と通信の付け足しの分、1割の余裕を見る。
        return expected >= most ? most : expected / 10 * 9
    }

    /// 半分以上の回で使った場面。同じ回数なら新しい方。
    private static func usualScene(_ recent: [SessionOutcome]) -> String? {
        var best: (id: String, count: Int)?
        for id in recent.compactMap(\.sceneId) {
            let count = recent.count { $0.sceneId == id }
            if count > (best?.count ?? 0) { best = (id, count) }
        }
        return best.flatMap { $0.count * 2 >= recent.count ? $0.id : nil }
    }

    /// 実際に使った設定のうち、ほかの回といちばん近いもの。平均を取ると、一度も使っていない見た目になるため。
    private static func usualEffects(_ recent: [SessionOutcome]) -> EffectSettings? {
        let all = recent.map(\.effects)
        return all
            .map { one in (one, all.reduce(0) { $0 + distance(one, $1) }) }
            .min { $0.1 < $1.1 }?.0
    }

    private static func distance(_ a: EffectSettings, _ b: EffectSettings) -> Int {
        zip(values(a), values(b)).reduce(0) { $0 + abs(thousandths($1.0) - thousandths($1.1)) }
            // 選んだ種類が違えば、つまみを端から端まで動かしたのと同じだけ離れているとみなす。
            + [a.makeup.look != b.makeup.look, a.filter?.id != b.filter?.id, a.accessory != b.accessory].count { $0 } * 1_000
    }

    private static func values(_ e: EffectSettings) -> [Float] {
        let makeup = e.makeup
        return [e.smoothing, e.brightness, e.contrast, e.saturation, e.warmth]
            + FaceShape.dials.map { e.shape[keyPath: $0] } + SkinCare.dials.map { e.skin[keyPath: $0] }
            // 選んでいないメイクの濃さは、見た目に出ない。
            + [makeup.amount, makeup.lip, makeup.cheek, makeup.brow, makeup.shadow, makeup.liner].map { makeup.look == nil ? 0 : $0 }
            + [e.filter?.amount ?? 0]
    }

    /// 端数は切り捨て（四捨五入は、負の数の .5 の向きが OS の標準ライブラリで違うため）。
    private static func thousandths(_ value: Float) -> Int { Int(value * 1_000) }

    /// 四捨五入。ちょうど半分は大きい方へ（Kotlin の `roundToInt` と同じ）。
    private static func tenths(_ celsius: Float) -> Int {
        Int((Double(celsius * 10) + 0.5).rounded(.down))
    }

    /// `values` に `prior` を `priorCount` 個足した中央値。偶数個なら真ん中2つの平均（端数は切り捨て）。
    static func medianWithPrior<Value: BinaryInteger>(_ values: some Sequence<Value>, prior: Value) -> Value {
        let sorted = (Array(values) + Array(repeating: prior, count: priorCount)).sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
