import Testing
@testable import LiveMediaCore

@Suite struct TimingTests {
    private let ms: Int64 = 1_000_000

    @Test func 揺れて届く30fpsから30も15も抜けずに取れる() {
        var random = Seeded(3)
        for (fps, expected) in [(30, 300), (15, 150), (24, 240)] {
            var pacer = FramePacer(fps: fps)
            let taken = (0..<300).filter { i in pacer.accept(Int64(i) * 1_000_000_000 / 30 + Int64.random(in: -3...3, using: &random) * ms) }.count
            #expect(abs(taken - expected) <= expected / 20, "\(fps): \(taken)")
        }
    }

    @Test func 長く途切れたあとも_まとめて取り返さない() {
        var pacer = FramePacer(fps: 30)
        let taken = [0, 5_000, 5_005, 5_034].map { pacer.accept($0 * ms) }
        #expect(taken == [true, true, false, true])
    }

    @Test func 時刻は配信の開始を0にして_必ず増える() {
        var gate = PtsGate(startNs: 1_000)
        let got = [999, 1_000, 1_500, 3_000, 2_500].map { gate.next($0) }
        #expect(got == [nil, 0, nil, 2, nil])
    }

    @Test func コマ数が落ちても_キーフレームの間隔は時刻で守る() {
        var schedule = KeyFrameSchedule(intervalSec: 2)
        let before = schedule.shouldRequest(ptsUs: 0)
        #expect(!before)
        schedule.onEncoded(ptsUs: 0, isKey: true)
        let first = [1_900_000, 2_000_000, 2_500_000, 3_000_000].map { schedule.shouldRequest(ptsUs: $0) }
        #expect(first == [false, true, false, true])
        schedule.onEncoded(ptsUs: 3_100_000, isKey: true)
        let second = [5_000_000, 5_100_000].map { schedule.shouldRequest(ptsUs: $0) }
        #expect(second == [false, true])
    }

    @Test func 更新の上限は守り_0なら1度も通さない() {
        var limiter = RateLimiter()
        let passed = (0..<300).filter { limiter.tryAcquire(nowNs: Int64($0) * 1_000_000_000 / 30, maxPerSec: 15) }.count
        #expect((145...155).contains(passed))
        let never = limiter.tryAcquire(nowNs: 1 << 60, maxPerSec: 0)
        #expect(!never)
    }

    @Test func 直近の95パーセンタイルと_止まったことの検出() {
        var recent = RollingPercentile(capacity: 100)
        #expect(recent.p95 == nil)
        for v in 1...200 { recent.add(Float(v)) }
        #expect(recent.p95 == 195)
        var stall = StallDetector(limitMs: 5_000)
        let stalled = [(1, 0), (1, 4_999), (1, 5_000), (2, 6_000)].map { stall.isStalled($0, nowMs: $1) }
        #expect(stalled == [false, false, true, false])
        stall.reset()
        let afterReset = stall.isStalled(2, nowMs: 60_000)
        #expect(!afterReset)
    }

    @Test func やり直しの間隔は延びて上限で止まる() {
        var retry = RetryDelay(firstMs: 500, maxMs: 5_000)
        var got = (0..<6).map { _ in retry.next() }
        retry.reset()
        got.append(retry.next())
        #expect(got == [500, 1_000, 2_000, 4_000, 5_000, 5_000, 500])
    }
}
