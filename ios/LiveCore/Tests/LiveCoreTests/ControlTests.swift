import Foundation
import LiveCoreTesting
import Testing

@testable import LiveCore

@Suite("画質の自動制御")
struct ControlTests {
    @Test func 時刻が戻った入力でも落ちず_待ちを短くしない() {
        var controller = DefaultQualityController(config: QualityConfig())
        controller.accept(.thermal(ThermalInput(atMs: 100_000, batteryC: 43)))
        controller.accept(.thermal(ThermalInput(atMs: 101_000, batteryC: 36)))
        controller.accept(.tick(TickInput(atMs: 50_000)))
        #expect(controller.accept(.tick(TickInput(atMs: 160_999))).thermalLevel == .hot)
        #expect(controller.accept(.tick(TickInput(atMs: 161_000))).thermalLevel == .warm)
    }

    @Test func 極端な値でも落ちない() {
        for value in [Int64.max, .min, 0] {
            var controller = DefaultQualityController(config: QualityConfig())
            for at in [0, value, 1_000] {
                controller.accept(.network(NetworkInput(
                    atMs: at, connected: true, queuedMs: value, queuedBytes: value,
                    sentKbps: Int(value), droppedVideoFrames: value
                )))
                controller.accept(.thermal(ThermalInput(atMs: at, batteryC: .greatestFiniteMagnitude)))
            }
            #expect(controller.state.fps >= QualityConfig.floorFps)
        }
    }

    @Test func 数でない値は_取れなかったのと同じに扱う() {
        var controller = DefaultQualityController(config: QualityConfig())
        for bad in [Float.nan, .infinity, -.infinity] {
            #expect(controller.accept(.thermal(ThermalInput(atMs: 0, status: ThermalStatus.none, headroom: bad, batteryC: bad))).thermalLevel == .normal)
        }
    }

    // ---- 性質の試験。どんな入力でも守ること ----

    @Test func どんな入力でも_下限を下回らず_選んだ画質を超えない() async throws {
        try await forRandomRuns { config, inputs in
            var controller = DefaultQualityController(config: config)
            return inputs.allSatisfy { input in
                let s = controller.accept(input)
                return (QualityConfig.floorFps...config.target.fps).contains(s.fps)
                    && (config.minBitrateKbps...config.target.videoBitrateKbps).contains(s.videoBitrateKbps)
                    && s.resolution <= config.target.resolution
                    // 0 にすると通知が止まったままになる。停止に当たる値はどこにも出さない。
                    && (1...config.widgetFps).contains(s.widgetFps)
            }
        }
    }

    @Test func criticalが続いても_配信できる画質を返し続ける() async throws {
        try await forRandomRuns { config, inputs in
            var controller = DefaultQualityController(config: config)
            inputs.forEach { controller.accept($0) }
            let last = inputs.last?.atMs ?? 0
            return (0..<200).allSatisfy { i in
                let s = controller.accept(.thermal(ThermalInput(atMs: last + Int64(i) * 10_000, status: .shutdown, headroom: 3, batteryC: 60)))
                return s.thermalLevel == .critical && s.resolution == .p480 && s.fps == QualityConfig.floorFps
                    && s.videoBitrateKbps >= config.minBitrateKbps
            }
        }
    }

    /// 熱だけ・回線だけの入力で見る。両方を混ぜると、片方の回復が、もう片方の悪化の直後に当たることがあり、それは正しい。
    @Test func 悪い入力から60秒たたずに上がらない_熱() async throws {
        var raises = 0
        try await forRandomRuns { config, inputs in
            var controller = DefaultQualityController(config: config)
            var before = controller.state
            var lastBadAt: Int64 = 0
            for input in inputs {
                if case .network = input { continue }
                // いまの段と同じかそれより熱い値が1つでもあれば「悪い」。境目の差は見ない（実装より甘くしない）。
                if case .thermal(let heat) = input, Self.roughLevel(heat, config.thermal) >= before.thermalLevel { lastBadAt = input.atMs }
                let after = controller.accept(input)
                if Self.isBetter(after, than: before) {
                    // 段は1つずつしか戻らない。
                    guard input.atMs - lastBadAt >= 60_000, after.thermalLevel.rank == before.thermalLevel.rank - 1 else { return false }
                    // 次の1段も、また60秒。
                    lastBadAt = input.atMs
                    raises += 1
                }
                before = after
            }
            return true
        }
        #expect(raises >= 150, "上がる場面が無いまま「守っている」と通ってしまわないように、回数も見る")
    }

    @Test func 悪い入力から60秒たたずに上がらない_回線() async throws {
        var raises = 0
        try await forRandomRuns { config, inputs in
            var controller = DefaultQualityController(config: config)
            var before = controller.state
            var lastBadAt: Int64 = 0
            var dropped: Int64 = 0
            for case .network(let input) in inputs {
                if !input.connected || input.queuedMs > 300 || input.droppedVideoFrames > dropped { lastBadAt = input.atMs }
                dropped = input.droppedVideoFrames
                let after = controller.accept(.network(input))
                if Self.isBetter(after, than: before) {
                    guard input.atMs - lastBadAt >= 60_000,
                          (after.fps != before.fps) != (after.videoBitrateKbps != before.videoBitrateKbps),
                          after.videoBitrateKbps <= before.videoBitrateKbps * 3 / 2
                    else { return false }
                    lastBadAt = input.atMs
                    raises += 1
                }
                before = after
            }
            return true
        }
        #expect(raises >= 150)
    }

    @Test func 詰まり始めてから_ビットレートが下限に着くまでコマ数を落とさない() async throws {
        try await forRandomRuns { config, inputs in
            var controller = DefaultQualityController(config: config)
            var before = controller.state
            for case .network(let input) in inputs {
                let after = controller.accept(.network(input))
                if after.fps < before.fps && after.videoBitrateKbps != config.minBitrateKbps { return false }
                before = after
            }
            return true
        }
    }

    /// 仕様4章の順（ウィジェット → 美肌 → プレビュー → コマ数 → 解像度）で、後のものだけが先に落ちることは無い。
    @Test func 落とす順は仕様どおりで_熱くなるほど軽くなる() {
        func lowered(_ a: ThermalStep, from b: ThermalStep) -> [Bool] {
            [a.widgetFps < b.widgetFps, a.beauty < b.beauty, a.preview < b.preview, a.fps < b.fps, a.resolution < b.resolution]
        }
        let steps = ThermalStep.allCases
        for (lighter, heavier) in zip(steps, steps.dropFirst()) {
            #expect(heavier.level >= lighter.level)
            #expect(!lowered(lighter, from: heavier).contains(true))
        }
        for step in steps {
            let order = lowered(step, from: .normal)
            #expect(!order.drop { $0 }.contains(true), "\(step): \(order)")
        }
    }

    private static func isBetter(_ a: QualityState, than b: QualityState) -> Bool {
        a.thermalLevel < b.thermalLevel || a.resolution > b.resolution || a.fps > b.fps || a.videoBitrateKbps > b.videoBitrateKbps
            || a.widgetFps > b.widgetFps || a.beauty > b.beauty || a.preview > b.preview
    }

    private static func roughLevel(_ i: ThermalInput, _ t: ThermalThresholds) -> ThermalLevel {
        let status = max(i.status ?? .none, i.cameraStatus ?? .none)
        let (battery, headroom) = (i.batteryC ?? 0, i.headroom ?? 0)
        if status >= .critical || battery >= t.criticalBatteryC || headroom >= t.criticalHeadroom { return .critical }
        if status >= .severe || battery >= t.hotBatteryC || headroom >= t.hotHeadroom { return .hot }
        if status >= .light || battery >= t.warmBatteryC || headroom >= t.warmHeadroom { return .warm }
        return .normal
    }

    /// 失敗したら同じ種で再現できるように、種を残す。
    private func forRandomRuns(_ holds: (QualityConfig, [ControlInput]) -> Bool) async throws {
        for seed in 0..<100 {
            var random = SeededRandom(seed)
            let config = try Self.randomConfig(&random)
            let ok = holds(config, Self.randomInputs(&random))
            #expect(ok, "seed=\(seed)")
            // 重い計算でスレッドをふさぎ続けると、実時間で待つほかの試験が時間切れになる。
            await Task.yield()
        }
    }

    private static func randomConfig(_ r: inout SeededRandom) throws -> QualityConfig {
        let kbps = Int.random(in: 300..<12_000, using: &r)
        let least = Int.random(in: 1...min(kbps, 2_000), using: &r)
        return try QualityConfig(
            target: QualityTarget(
                resolution: Resolution.allCases.randomElement(using: &r) ?? .p1080,
                fps: Int.random(in: QualityConfig.floorFps...60, using: &r), videoBitrateKbps: kbps
            ),
            startBitrateKbps: Int.random(in: least...kbps, using: &r),
            minBitrateKbps: least,
            widgetFps: Int.random(in: 1...QualityConfig.maxWidgetFps, using: &r)
        )
    }

    /// 荒れた時間と落ち着いた時間を交互に作る。荒れっぱなしだと、上がる場面が1度も試されないため。
    private static func randomInputs(_ r: inout SeededRandom) -> [ControlInput] {
        var at: Int64 = 0
        var dropped: Int64 = 0
        return (0..<1_500).map { i in
            let calm = (i / 250) % 2 == 1
            // 落ち着いた時間は、測定が途切れたとみなされる5秒より短い間隔にする。
            let gaps: [Int64] = calm ? [0, 10, 700, 1_000, 1_000, 1_300] : [0, 10, 1_000, 5_000, 12_000]
            at += gaps.randomElement(using: &r) ?? 0
            func chance(_ n: Int) -> Bool { Int.random(in: 0..<n, using: &r) == 0 }
            func anyStatus() -> ThermalStatus? { ThermalStatus.allCases.randomElement(using: &r) }
            switch Int.random(in: 0..<10, using: &r) {
            case 0...2:
                return .thermal(ThermalInput(
                    atMs: at,
                    status: calm ? ThermalStatus.none : chance(2) ? anyStatus() : nil,
                    headroom: chance(3) ? nil : Float.random(in: 0..<(calm ? 0.5 : 1.5), using: &r),
                    batteryC: chance(3) ? nil : Float.random(in: 25..<(calm ? 35 : 55), using: &r),
                    cameraStatus: !calm && chance(4) ? anyStatus() : nil
                ))
            case 3...8:
                if !calm && chance(6) { dropped += Int64.random(in: 1..<60, using: &r) }
                return .network(NetworkInput(
                    atMs: at, connected: calm || !chance(12),
                    queuedMs: Int64.random(in: calm ? 0...300 : 0...4_999, using: &r),
                    queuedBytes: Int64.random(in: 0..<5_000_000, using: &r),
                    sentKbps: Int.random(in: 0..<12_000, using: &r), droppedVideoFrames: dropped
                ))
            default:
                return .tick(TickInput(atMs: at))
            }
        }
    }

    // ---- 判断の結果が次の入力に返ってくる、輪になった動き。回線と熱は簡単な計算の模型で、**実機の結果ではない** ----

    private struct Link {
        let capacityKbps: (Int) -> Int
        private var queuedKbit = 0.0
        private var dropped: Int64 = 0

        init(_ capacityKbps: @escaping (Int) -> Int) { self.capacityKbps = capacityKbps }

        /// 1秒ぶん。溜まりが3秒を超えたら、送る側が古い映像を捨てる。
        mutating func second(_ t: Int, videoKbps: Int) -> NetworkInput {
            let produced = Double(videoKbps) + 128
            let sent = min(queuedKbit + produced, Double(capacityKbps(t)))
            queuedKbit += produced - sent
            var queuedMs = Int64(queuedKbit / produced * 1_000)
            if queuedMs > 3_000 {
                queuedKbit = produced * 0.5
                queuedMs = 500
                dropped += 60
            }
            return NetworkInput(
                atMs: Int64(t) * 1_000, connected: true, queuedMs: max(queuedMs, 40), queuedBytes: Int64(queuedKbit * 125),
                sentKbps: Int(sent), droppedVideoFrames: dropped
            )
        }
    }

    private func drive(_ seconds: Int, _ capacityKbps: @escaping (Int) -> Int) -> (states: [QualityState], inputs: [NetworkInput]) {
        var controller = DefaultQualityController(config: QualityConfig())
        var link = Link(capacityKbps)
        var inputs: [NetworkInput] = []
        let states = (0..<seconds).map { t in
            inputs.append(link.second(t, videoKbps: controller.state.videoBitrateKbps))
            return controller.accept(.network(inputs[t]))
        }
        return (states, inputs)
    }

    @Test func 細い回線では_さばける量に落ち着き_何度も上下しない() {
        let states = drive(3_600) { _ in 2_600 }.states
        let rates = states.map(\.videoBitrateKbps)
        // 上げてみては詰まるのをくり返さない（待ちが延びるので、後の30分は数えるほど）。
        #expect(zip(rates[1_800...], rates[1_801...]).count { $0 != $1 } <= 12)
        let later = rates.dropFirst(60)
        #expect(later.count { $0 <= 2_600 } >= later.count * 95 / 100)
        #expect(later.reduce(0, +) / later.count >= 1_300)
        #expect(states.dropFirst(60).allSatisfy { $0.fps == 30 })
    }

    @Test func 急に細くなっても_10秒で溜まりが増えなくなる() {
        let run = drive(300) { $0 < 60 ? 9_000 : 1_800 }
        #expect(run.inputs[70...].allSatisfy { $0.queuedMs < 3_000 })
        #expect(run.states[70..<110].allSatisfy { $0.videoBitrateKbps <= 1_700 })
    }

    @Test func 回線が戻れば_10分以内に選んだ画質へ戻る() {
        let states = drive(1_200) { (60..<180).contains($0) ? 700 : 9_000 }.states
        #expect(states[175].fps == QualityConfig.floorFps)
        #expect(states[780].videoBitrateKbps == 6_000 && states[780].fps == 30)
        #expect(states.last?.limits == [])
    }

    /// 熱の模型は「上昇幅が飽和する・時定数30分」。画質を落とすほど発熱が減るとする（減り方は仮の数）。
    private func heat(ambientC: Double, minutes: Int) -> [QualityState] {
        var controller = DefaultQualityController(config: QualityConfig())
        var battery = ambientC + 3
        return (0..<minutes * 6).map { i in
            let load = switch controller.state.resolution {
            case .p1440: 1.6
            case .p1080: controller.state.fps == 30 ? 1.0 : 0.85
            case .p720: 0.65
            case .p480: 0.4
            }
            let settle = ambientC + 20 * load
            battery = settle + (battery - settle) * exp(-10.0 / 1_800)
            return controller.accept(.thermal(ThermalInput(atMs: Int64(i) * 10_000, status: ThermalStatus.none, batteryC: Float(battery))))
        }
    }

    @Test func 夏の35度で4時間でも_解像度を何度も行き来しない() {
        let states = heat(ambientC: 35, minutes: 240)
        #expect(states.contains { $0.thermalLevel >= .hot })
        // 符号化器の作り直しは視聴者の画が乱れるので、平均して10分に1回より少ないこと。
        #expect(zip(states, states.dropFirst()).count { $0.resolution != $1.resolution } <= 24)
    }

    @Test func 涼しい部屋なら_2時間ずっと1080pのまま() {
        #expect(heat(ambientC: 18, minutes: 120).allSatisfy { $0.resolution == .p1080 && $0.fps == 30 })
    }
}
