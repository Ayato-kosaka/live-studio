import Foundation
import LiveCoreTesting
import Testing

@testable import LiveCore

@Suite("個人に合わせた設定")
struct ProfileTests {
    private let personalizer = DefaultPersonalizer()
    private let start: Int64 = 5_000

    private func outcome(_ n: Int, durationSec: Int64 = 7_200) -> SessionOutcome {
        SessionOutcome(startedAtEpochMs: Int64(n) * 86_400_000, durationSec: durationSec, target: QualityTarget())
    }

    // ---- 提案と学習 ----

    @Test func 学んだ回は新しい順に_50件まで残る() {
        var random = SeededRandom(1)
        let learned = (1...60).shuffled(using: &random).reduce(StreamProfile()) { personalizer.learn(profile: $0, outcome: outcome($1)) }
        #expect(learned.outcomes.map(\.startedAtEpochMs) == (11...60).reversed().map { Int64($0) * 86_400_000 })
    }

    @Test func 短い試し撮りと_切っている間は学ばない() {
        #expect(personalizer.learn(profile: StreamProfile(), outcome: outcome(1, durationSec: 299)).outcomes.isEmpty)
        #expect(personalizer.learn(profile: StreamProfile(), outcome: outcome(1, durationSec: 300)).outcomes.count == 1)
        let off = StreamProfile(enabled: false, outcomes: [outcome(1)])
        #expect(personalizer.learn(profile: off, outcome: outcome(2)) == off)
    }

    @Test func 同じ配信を2度渡しても_1回ぶんとして数える() {
        let once = personalizer.learn(profile: StreamProfile(), outcome: outcome(1, durationSec: 600))
        #expect(personalizer.learn(profile: once, outcome: outcome(1)).outcomes.map(\.durationSec) == [7_200])
    }

    @Test func 遠隔で変えた境目を元にして_そこから下げる() throws {
        let base = try ThermalThresholds(warmBatteryC: 38, hotBatteryC: 41, criticalBatteryC: 44)
        let outcomes = (0..<4).map { n in
            var one = outcome(n)
            one.batteryCAtSevere = 40
            return one
        }
        let config = DefaultPersonalizer(thresholds: base, widgetFps: 10)
            .suggest(profile: StreamProfile(outcomes: outcomes), context: StartContext(network: .wifi)).config
        #expect([config.thermal.warmBatteryC, config.thermal.hotBatteryC, config.thermal.criticalBatteryC] == [36, 39, 42])
        #expect(config.widgetFps == 10)
    }

    /// 履歴のどの1回をどんな値に置き換えても、既定値へ寄せた分より大きくは動かない。
    @Test func 普通の履歴に異常な1回が混ざっても_大きく振れない() async throws {
        for seed in 0..<500 {
            await Task.yield()
            var r = SeededRandom(seed)
            let usual = Int.random(in: 1_500..<6_000, using: &r)
            let normal = (0..<Int.random(in: 5..<12, using: &r)).map { n in
                var one = outcome(n)
                one.networks = [NetworkOutcome(kind: .cellular, seconds: 7_000, sustainedKbps: usual + Int.random(in: -100..<100, using: &r))]
                return one
            }
            var broken = normal
            let i = Int.random(in: 0..<broken.count, using: &r)
            broken[i].networks[0].sustainedKbps = [0, 1, 100, 90_000].randomElement(using: &r) ?? 0
            broken[i].maxThermalLevel = .critical
            broken[i].secondsToLevel = [.critical: 1]
            broken[i].batteryCAtSevere = [-100, 30, 200, .nan].randomElement(using: &r)
            let context = StartContext(network: .cellular)
            let a = personalizer.suggest(profile: StreamProfile(outcomes: normal), context: context).config
            let b = personalizer.suggest(profile: StreamProfile(outcomes: broken), context: context).config
            #expect(a.target == b.target && a.thermal == b.thermal, "seed=\(seed)")
            // 設定の9割を境に「回線の限界は見えていない」とみなすので、そこをまたぐ1段ぶん（約2割）までは動く。
            #expect(abs(a.startBitrateKbps - b.startBitrateKbps) <= 1_300, "seed=\(seed)")
        }
    }

    /// どんな履歴でも、利用者の設定を超えず、設定の型の決まりを破らない。
    @Test func でたらめな履歴でも_利用者の設定の内に収まる() async throws {
        for seed in 0..<1_000 {
            await Task.yield()
            var r = SeededRandom(seed)
            let profile = StreamProfile(outcomes: try (0..<Int.random(in: 0..<20, using: &r)).map { _ in try randomOutcome(&r) })
            let user = try randomTarget(&r)
            let context = StartContext(
                network: r.pick(NetworkKind.allCases), batteryC: r.pick([nil, 20, 35, 45, .nan]), charging: r.pick([true, false]), userTarget: user
            )
            let config = personalizer.suggest(profile: profile, context: context).config
            let ok = config.target.resolution <= user.resolution && config.target.resolution >= min(user.resolution, .p720)
                && config.target.fps <= user.fps && config.target.videoBitrateKbps <= user.videoBitrateKbps
                && (37...42).contains(config.thermal.hotBatteryC)
            #expect(ok, "seed=\(seed)")
            // 端末の中では検査を通らずに作るので、ここで外から作るときの検査に通す。
            #expect(throws: Never.self, "seed=\(seed)") {
                try QualityConfig(
                    target: config.target, startBitrateKbps: config.startBitrateKbps, minBitrateKbps: config.minBitrateKbps,
                    widgetFps: config.widgetFps, thermal: config.thermal
                )
            }
            #expect(config == personalizer.suggest(profile: profile, context: context).config)
        }
    }

    private func randomTarget(_ r: inout SeededRandom) throws -> QualityTarget {
        try QualityTarget(
            resolution: r.pick(Resolution.allCases), fps: Int.random(in: 15...60, using: &r), videoBitrateKbps: Int.random(in: 1..<20_000, using: &r)
        )
    }

    private func randomOutcome(_ r: inout SeededRandom) throws -> SessionOutcome {
        var seconds: [ThermalLevel: Int64] = [:]
        for level in ThermalLevel.allCases where Bool.random(using: &r) { seconds[level] = Int64.random(in: -5..<10_000_000_000, using: &r) }
        return SessionOutcome(
            startedAtEpochMs: Int64.random(in: 0..<1_000, using: &r),
            durationSec: Int64.random(in: 0..<100_000, using: &r),
            target: try randomTarget(&r),
            startBatteryC: r.pick([nil, 10, 35]),
            charging: r.pick([true, false]),
            maxThermalLevel: r.pick(ThermalLevel.allCases),
            secondsToLevel: seconds,
            batteryCAtSevere: r.pick([nil, 0, 31, 44, 99]),
            networks: (0..<Int.random(in: 0..<4, using: &r)).map { _ in
                NetworkOutcome(
                    kind: r.pick(NetworkKind.allCases), seconds: Int64.random(in: 0..<9_000, using: &r),
                    sustainedKbps: Int.random(in: -10..<Int(Int32.max), using: &r)
                )
            },
            sceneId: r.pick([nil, "a", "b"]),
            effects: try EffectSettings(smoothing: Float.random(in: 0...1, using: &r), warmth: Float.random(in: -1...1, using: &r))
        )
    }

    // ---- 1回ぶんの記録 ----

    private struct Session {
        var controller: DefaultQualityController
        var recorder: OutcomeRecorder

        init(_ config: QualityConfig, start: Int64) {
            controller = DefaultQualityController(config: config)
            recorder = OutcomeRecorder(startedAtMs: start, startedAtEpochMs: 1_798_452_000_000, target: config.target)
        }

        mutating func feed(_ input: ControlInput, _ kind: NetworkKind? = .cellular) {
            recorder.accept(input, state: controller.accept(input), network: kind)
        }
    }

    private func network(_ second: Int, _ sent: Int, queued: Int = 50, connected: Bool = true) -> ControlInput {
        .network(NetworkInput(atMs: start + Int64(second) * 1_000, connected: connected, queuedMs: Int64(queued), queuedBytes: 0, sentKbps: sent))
    }

    private func heat(_ second: Int64, _ status: ThermalStatus, _ battery: Float? = nil) -> ControlInput {
        .thermal(ThermalInput(atMs: start + second * 1_000, status: status, batteryC: battery))
    }

    @Test func 段に届いた時刻と_severeのときの温度を残す() {
        var s = Session(QualityConfig(), start: start)
        for input in [heat(0, .none, 34), heat(60, .none, 39), heat(120, .severe, 40.5), heat(180, .severe, 43)] { s.feed(input) }
        let outcome = s.recorder.finish(atMs: start + 600_000, sceneId: "walk")
        #expect(outcome.secondsToLevel == [.warm: 60, .hot: 120])
        #expect(outcome.maxThermalLevel == .hot)
        #expect(outcome.batteryCAtSevere == 40.5)
        #expect(outcome.startBatteryC == 34 && outcome.maxBatteryC == 43)
        #expect(outcome.durationSec == 600 && outcome.sceneId == "walk")
    }

    @Test func 送れた量の低い方から10パーセントを_回線ごとに残す() {
        var s = Session(QualityConfig(), start: start)
        for t in 0...1_000 { s.feed(network(t, t % 20 == 0 ? 4_000 : 6_100)) }
        for t in 1_001...1_300 { s.feed(network(t, 6_100), .wifi) }
        let networks = s.recorder.finish(atMs: start + 1_300_000).networks
        #expect(networks.first == NetworkOutcome(kind: .cellular, seconds: 1_000, sustainedKbps: 6_100))
        #expect(networks.last?.kind == .wifi && networks.last?.seconds == 300)
    }

    @Test func 詰まる回線では_実際に送れた量が残る() throws {
        var s = Session(QualityConfig(), start: start)
        for t in 0...60 { s.feed(network(t, 2_000, queued: 1_000 + t * 10)) }
        for t in 61...600 { s.feed(network(t, 1_900)) }
        let networks = s.recorder.finish(atMs: start + 600_000).networks
        #expect(networks.count == 1)
        #expect((1_800...2_000).contains(try #require(networks.first).sustainedKbps))
    }

    /// 低く始めた回の、上げていく途中を学ぶと、次もまた低く始まって抜け出せなくなる。
    @Test func 回線の限界が見えていない間は数えない() throws {
        var climbing = Session(try QualityConfig(startBitrateKbps: 2_000), start: start)
        for t in 0...100 { climbing.feed(network(t, 2_100)) }
        var hot = Session(QualityConfig(), start: start)
        hot.feed(heat(0, .critical))
        for t in 0...600 { hot.feed(network(t, 1_600)) }
        var away = Session(QualityConfig(), start: start)
        for t in 0...300 { away.feed(network(t, 0, connected: false)) }
        for t in 301...600 { away.feed(network(t, 6_000), nil) }
        for (name, s) in [("上げていく途中", climbing), ("熱で落としている", hot), ("切れている・種類が不明", away)] {
            #expect(s.recorder.finish(atMs: start + 600_000).networks.isEmpty, "\(name)")
        }
    }

    /// 記録 → 学ぶ → 提案、の一続き。
    @Test func 遅い回線の配信を3回学ぶと_次は低く始まる() {
        var profile = StreamProfile()
        for n in 0..<3 {
            let config = personalizer.suggest(profile: profile, context: StartContext(network: .cellular)).config
            if n == 0 { #expect(config.startBitrateKbps == 6_000) }
            var s = Session(config, start: start)
            for t in 0...30 { s.feed(network(t, 2_500, queued: 1_000 + t * 10)) }
            for t in 31...1_800 { s.feed(network(t, 2_400)) }
            var outcome = s.recorder.finish(atMs: start + 1_800_000)
            outcome.startedAtEpochMs = Int64(n)
            profile = personalizer.learn(profile: profile, outcome: outcome)
        }
        #expect((1_500...2_500).contains(personalizer.suggest(profile: profile, context: StartContext(network: .cellular)).config.startBitrateKbps))
        #expect(personalizer.suggest(profile: profile, context: StartContext(network: .wifi)).config.startBitrateKbps == 6_000)
    }

    // ---- 保存 ----

    @Test func 書いたものが読め_途中のファイルを残さない() async throws {
        let folder = try TemporaryFolder()
        let file = folder.url.appendingPathComponent("nested/profile.json")
        let sample = StreamProfile(enabled: false, outcomes: [outcome(1)])
        let store = FileProfileStore(file: file)
        #expect(await store.load() == StreamProfile())
        try await store.save(sample)
        #expect(await FileProfileStore(file: file).load() == sample)
        #expect(try folder.names("nested") == ["profile.json"])
        try await store.reset()
        #expect(await store.load() == StreamProfile(enabled: false), "初期化しても、提案を切った設定は残る")
        for text in ["", "{", "[]", #"{"version":99}"#, #"{"outcomes":[{"durationSec":"x"}]}"#] {
            try Data(text.utf8).write(to: file)
            #expect(await FileProfileStore(file: file).load() == StreamProfile(), "\(text)")
        }
    }
}

extension SeededRandom {
    mutating func pick<Element>(_ from: [Element]) -> Element {
        from[Int.random(in: 0..<from.count, using: &self)]
    }
}
