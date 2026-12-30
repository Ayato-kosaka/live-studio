import Foundation
import LiveCore
import LiveCoreTesting
import Synchronization
import Testing
@testable import LiveStream

/// 切れ方・断られ方・回線の変わり方への応じ方を、仮想の時刻で見る。
@Suite struct ReconnectTests {
    private final class FakeLink: PublishLink {
        struct State {
            var openedAt: Int64 = 0
            var sent: [(frame: EncodedFrame, atMs: Int64)] = []
            var newVideos = 0
            var finished = false
            var aborted = false
            var gone = false
            var stuckSince: Int64?
        }

        let time: VirtualTime
        let onOpen: @Sendable (FakeLink) async throws -> Void
        let state = Mutex(State())
        /// 値が入ったら、その失敗で切れる。
        private let lost: AsyncStream<PublishFailure>
        private let lose: AsyncStream<PublishFailure>.Continuation

        init(_ time: VirtualTime, onOpen: @escaping @Sendable (FakeLink) async throws -> Void) {
            self.time = time
            self.onOpen = onOpen
            (lost, lose) = AsyncStream.makeStream()
            state.withLock { $0.openedAt = time.monotonicMs() }
        }

        func fail(_ failure: PublishFailure) { lose.yield(failure) }

        func open(_ target: PublishTarget, codec: VideoCodec) async throws { try await onOpen(self) }

        func sendFormats(video: VideoFormat?, audio: AudioFormat?, newVideo: VideoFormat?, newAudio: AudioFormat?, timestampMs: Int64) async throws {
            state.withLock { $0.newVideos += newVideo == nil ? 0 : 1 }
        }

        func sendFrame(_ frame: EncodedFrame, codec: VideoCodec, timestampMs: Int64) async throws {
            while state.withLock({ $0.stuckSince != nil }) { try await time.sleep(ms: 1_000_000_000) }
            state.withLock { $0.sent.append((frame, timestampMs)) }
        }

        func readUntilClosed() async throws {
            for await failure in lost { throw PublishError(failure, "test") }
            try Task.checkCancellation()
        }

        func finish() async throws { state.withLock { $0.finished = true } }

        func blockedMs() -> Int64 { state.withLock { $0.stuckSince.map { max(0, time.monotonicMs() - $0) } ?? 0 } }

        var isGone: Bool { state.withLock { $0.gone } }

        func abort() {
            state.withLock { $0.aborted = true }
            lose.finish()
        }
    }

    private final class Rig: Sendable {
        typealias Open = @Sendable (FakeLink) async throws -> Void
        let time = VirtualTime()
        let publisher: RtmpStreamPublisher
        private let made: Links

        final class Links: Sendable {
            let links = Mutex<[FakeLink]>([])
            let onOpen = Mutex<Open> { _ in }
        }

        init() {
            let (time, made) = (time, Links())
            self.made = made
            publisher = RtmpStreamPublisher(
                clock: time,
                links: { _ in
                    let link = FakeLink(time, onOpen: made.onOpen.withLock { $0 })
                    made.links.withLock { $0.append(link) }
                    return link
                },
                random: { 0.5 },
                limits: QueueLimits(),
                executor: time
            )
            publisher.onVideoFormat(videoFormat())
            publisher.onAudioFormat(audioFormat())
        }

        deinit {
            publisher.close()
            time.runCurrent()
        }

        var links: [FakeLink] { made.links.withLock { $0 } }
        var last: FakeLink { links.last! }
        var state: PublishState { publisher.state.value }

        func onOpen(_ open: @escaping Open) { made.onOpen.withLock { $0 = open } }

        func refuse(_ failure: PublishFailure = .network) { onOpen { _ in throw PublishError(failure, "test") } }

        func accept() { onOpen { _ in } }

        func start(giveUpAfterMs: Int64? = nil) throws {
            let target = try PublishTarget(url: "rtmp://127.0.0.1/live2", streamKey: Secret("k"))
            try publisher.start(target, policy: ReconnectPolicy(jitter: 0, giveUpAfterMs: giveUpAfterMs))
        }

        /// 終わるまで動かし、かかった仮想の時間を返す。
        func stop() throws -> Int64 {
            let before = time.monotonicMs()
            try time.run { [publisher] in await publisher.stop() }
            return time.monotonicMs() - before
        }

        var isReconnecting: Bool { if case .reconnecting = state { true } else { false } }

        var cause: PublishFailure? { if case .reconnecting(_, _, _, let cause) = state { cause } else { nil } }
    }

    @Test func 三十分の圏外でもあきらめず_間隔を延ばしながら同じ配信に戻る() throws {
        let rig = Rig()
        try rig.start()
        rig.time.advance(ms: 20_000)
        rig.refuse()
        rig.last.fail(.network)
        rig.time.runCurrent()
        #expect(rig.state == .reconnecting(lostAtMs: 20_000, attempt: 1, nextAttemptAtMs: 21_000, cause: .network))
        rig.time.advance(ms: 30 * 60_000)
        let opened = rig.links.dropFirst().map { $0.state.withLock { $0.openedAt } }
        let gaps = zip(opened, opened.dropFirst()).map { $1 - $0 }
        #expect(Array(gaps.prefix(6)) == [2_000, 4_000, 8_000, 16_000, 30_000, 30_000])
        #expect(gaps.allSatisfy { $0 <= 30_000 }, "戻った後、長くても30秒で気づく")
        rig.accept()
        rig.time.advance(ms: 30_001)
        guard case .live(_, 1) = rig.state else { Issue.record("\(rig.state)"); return }
        #expect(rig.links.dropLast().allSatisfy { $0.state.withLock { $0.aborted } }, "古い接続を残さない")
    }

    @Test func 上限を付けたら_過ぎたところであきらめる() throws {
        let rig = Rig()
        try rig.start(giveUpAfterMs: 600_000)
        rig.time.runCurrent()
        rig.refuse()
        rig.last.fail(.network)
        rig.time.advance(ms: 599_000)
        #expect(rig.isReconnecting)
        rig.time.advance(ms: 2_000)
        #expect(rig.state == .failed(.gaveUp))
        rig.accept()
        try rig.start()
        rig.time.runCurrent()
        #expect(rig.state.isLive)
    }

    @Test func 最初に断られたら知らせて止まり_配信中に断られたらつなぎ直す() throws {
        let rig = Rig()
        rig.refuse(.rejected)
        try rig.start()
        rig.time.runCurrent()
        #expect(rig.state == .failed(.rejected))
        rig.time.advance(ms: 120_000)
        #expect(rig.links.count == 1)

        rig.accept()
        try rig.start()
        rig.time.runCurrent()
        rig.refuse(.rejected)
        rig.last.fail(.network)
        rig.time.advance(ms: 60_000)
        #expect(rig.cause == .rejected)
    }

    @Test func 最初の接続が圏外や証明書のせいで失敗しても_続ける() throws {
        let rig = Rig()
        rig.refuse(.tls)
        try rig.start()
        rig.time.runCurrent()
        #expect(rig.cause == .tls)
        rig.accept()
        rig.time.advance(ms: 1_001)
        #expect(rig.state == .live(sinceMs: 1_000, reconnects: 0))
    }

    @Test func 回線が変わったら待ち時間を飛ばしてすぐ試し_間隔も最初に戻す() throws {
        let rig = Rig()
        try rig.start()
        rig.time.runCurrent()
        rig.refuse()
        rig.last.fail(.network)
        rig.time.advance(ms: 100_000)
        let before = rig.links.count
        rig.publisher.onNetworkChanged()
        rig.time.runCurrent()
        #expect(rig.links.count == before + 1)
        guard case .reconnecting(_, _, let next, _) = rig.state else { Issue.record("\(rig.state)"); return }
        #expect(next == rig.time.monotonicMs() + 1_000)
        rig.accept()
        rig.publisher.onNetworkChanged()
        rig.time.runCurrent()
        #expect(rig.state.isLive)
    }

    @Test func 接続を試している途中で回線が変わったら_前の回線の時間切れを待たない() throws {
        let rig = Rig()
        rig.onOpen { try await $0.time.sleep(ms: 1_000_000_000) }
        try rig.start()
        rig.time.advance(ms: 1_000)
        rig.publisher.onNetworkChanged()
        rig.time.runCurrent()
        #expect(rig.links.count == 1)
        rig.accept()
        rig.time.advance(ms: RtmpStreamPublisher.hurryMs + 1)
        #expect(rig.links.count == 2)
        #expect(rig.state.isLive)
    }

    @Test func 使っていた回線が無くなったら_書き込みの詰まりを待たずにつなぎ直す() throws {
        let rig = Rig()
        try rig.start()
        rig.time.advance(ms: 15_000)
        rig.publisher.onNetworkChanged()
        rig.time.runCurrent()
        #expect(rig.links.count == 1, "まだ使える回線は切らない")
        rig.last.state.withLock { $0.gone = true }
        rig.publisher.onNetworkChanged()
        rig.time.advance(ms: 1)
        #expect(rig.links.count == 2)
    }

    @Test func 知らせの無い圏外は_書き込みが進まないことで見つける() throws {
        let rig = Rig()
        try rig.start()
        rig.time.advance(ms: 20_000)
        rig.last.state.withLock { $0.stuckSince = 20_000 }
        rig.publisher.onFrame(videoFrame(20_000, key: true))
        rig.time.advance(ms: RtmpStreamPublisher.blockedLimitMs - 600)
        #expect(rig.state.isLive)
        rig.time.advance(ms: 1_200)
        #expect(rig.isReconnecting)
        #expect(rig.last.state.withLock { $0.aborted })
    }

    @Test func 答えない相手は15秒で見切る() throws {
        let rig = Rig()
        rig.onOpen { try await $0.time.sleep(ms: 1_000_000_000) }
        try rig.start()
        rig.time.advance(ms: 14_999)
        #expect(rig.state == .connecting)
        rig.time.advance(ms: 2)
        #expect(rig.isReconnecting)
        #expect(rig.last.state.withLock { $0.aborted })
    }

    @Test func つながってすぐ切れる相手には_間隔を延ばし続ける() throws {
        let rig = Rig()
        rig.onOpen { $0.fail(.network) }
        try rig.start()
        rig.time.advance(ms: 100_000)
        #expect(rig.links.count < 9, "\(rig.links.count)回つないだ")
    }

    @Test func つなぐたびに形とキーフレームから始め_時刻は続きになる() throws {
        let rig = Rig()
        let requests = countRequests(rig)
        try rig.start()
        rig.time.runCurrent()
        #expect(requests.count == 1)
        rig.publisher.onFrame(videoFrame(0, key: true))
        rig.publisher.onFrame(audioFrame(10))
        rig.publisher.onFrame(videoFrame(40))
        rig.time.runCurrent()
        rig.last.fail(.network)
        rig.time.runCurrent()
        rig.publisher.onFrame(videoFrame(500, key: true))
        rig.publisher.onFrame(audioFrame(510))
        rig.time.advance(ms: 1_001)
        rig.publisher.onFrame(videoFrame(1_010))
        rig.publisher.onFrame(audioFrame(1_020))
        rig.publisher.onFrame(videoFrame(1_050, key: true))
        rig.publisher.onFrame(audioFrame(1_060))
        rig.time.runCurrent()
        #expect(requests.count == 2)
        let sent = rig.links.map { $0.state.withLock { $0.sent } }
        #expect(sent[0].map(\.atMs) == [0, 10, 40])
        #expect(sent[1].map(\.atMs) == [1_050, 1_060])
        #expect(sent[1].first?.frame.isKeyFrame == true)
        #expect(rig.links[1].state.withLock { $0.newVideos } == 1)
        rig.time.advance(ms: 1_000)
        #expect(rig.publisher.stats.value.droppedVideoFrames == 2)
        #expect(rig.publisher.stats.value.droppedAudioFrames == 0)
    }

    private func countRequests(_ rig: Rig) -> Counter {
        let requests = Counter()
        rig.time.launch { [asks = rig.publisher.keyFrameRequests] in
            for await _ in asks { requests.add() }
        }
        return requests
    }

    @Test func キーフレームが来るまで毎秒頼む() throws {
        let rig = Rig()
        let requests = countRequests(rig)
        try rig.start()
        rig.time.advance(ms: 3_500)
        #expect(requests.count == 4)
        rig.publisher.onFrame(videoFrame(0, key: true))
        rig.time.advance(ms: 5_000)
        #expect(requests.count == 4)
    }

    @Test func 音すら追いつかない回線では_溜め続けずにつなぎ直す() throws {
        let rig = Rig()
        try rig.start()
        rig.time.runCurrent()
        rig.publisher.onFrame(videoFrame(0, key: true))
        rig.time.runCurrent()
        rig.last.state.withLock { $0.stuckSince = .max / 2 }
        for ms in stride(from: Int64(0), through: 21_000, by: 20) { rig.publisher.onFrame(audioFrame(ms)) }
        rig.time.advance(ms: 600)
        #expect(rig.isReconnecting)
        #expect(rig.publisher.stats.value.network.queuedMs == 0)
    }

    @Test func 終了は残りを送ってから告げ_つなぎ直しの途中なら待たずに終わる() throws {
        let rig = Rig()
        try rig.start()
        rig.time.runCurrent()
        rig.publisher.onFrame(videoFrame(0, key: true))
        rig.publisher.onFrame(audioFrame(10))
        _ = try rig.stop()
        #expect(rig.state == .idle)
        #expect(rig.last.state.withLock { $0.sent.count } == 2)
        #expect(rig.last.state.withLock { $0.finished })
        rig.publisher.onFrame(videoFrame(40, key: true))
        #expect(try rig.stop() == 0)

        rig.refuse()
        try rig.start()
        rig.time.advance(ms: 60_000)
        #expect(try rig.stop() == 0)
        #expect(rig.state == .idle)
        let attempts = rig.links.count
        rig.time.advance(ms: 120_000)
        #expect(rig.links.count == attempts)
    }

    @Test func 送り切れなくても_終了は決めた長さで終わる() throws {
        let rig = Rig()
        try rig.start()
        rig.time.runCurrent()
        rig.last.state.withLock { $0.stuckSince = 0 }
        rig.publisher.onFrame(videoFrame(0, key: true))
        #expect(try rig.stop() <= RtmpStreamPublisher.flushMs)
        #expect(!rig.last.state.withLock { $0.finished })
        #expect(rig.state == .idle)
    }

    /// 25fps・2秒ごとのキーフレームと音を、`seconds` のあいだ時刻のとおりに渡す。
    private func feed(_ rig: Rig, seconds: Int64) {
        for _ in 0..<(seconds * 25) {
            let now = rig.time.monotonicMs()
            rig.publisher.onFrame(videoFrame(now, key: now % 2_000 == 0))
            rig.publisher.onFrame(audioFrame(now))
            rig.time.advance(ms: 40)
        }
    }

    @Test func 三十秒の遅延は_始めに1回だけつないで確かめ_時刻が近づくまでつながず_決めた長さだけ遅れて全部届く() throws {
        let rig = Rig()
        rig.publisher.setDelay(ms: 30_000)
        try rig.start()
        try check(rig)
        feed(rig, seconds: 24)
        #expect(rig.links.count == 1, "本番の接続は、最初の絵の少し前まで張らない")
        #expect(rig.state == .delayed)
        feed(rig, seconds: 2)
        #expect(rig.links.count == 2)
        feed(rig, seconds: 14)
        #expect(rig.state.isLive)
        #expect(rig.state == .live(sinceMs: rig.last.state.withLock { $0.openedAt }, reconnects: 0), "予定どおりの接続は、つなぎ直しに数えない")
        let sent = rig.last.state.withLock { $0.sent.map(\.atMs) }
        #expect(sent.first == Self.checkMs)
        #expect((9_800...10_000).contains((sent.last ?? 0) - Self.checkMs), "\(sent.last ?? 0)")
        #expect(rig.publisher.stats.value.network.queuedMs < 200)

        // 送り切ってから終える。
        let before = rig.time.monotonicMs()
        try rig.time.run { [publisher = rig.publisher] in await publisher.drainDelay() }
        #expect((29_000...31_000).contains(rig.time.monotonicMs() - before))
        _ = try rig.stop()
        #expect(rig.last.state.withLock { $0.sent.count } == 40 * 25 * 2)
        #expect(rig.publisher.stats.value.droppedVideoFrames == 0)
    }

    /// 確かめるのにかかる時間。その前に撮れた分は送らない。
    private static let checkMs: Int64 = 2_000

    /// 確かめる接続が閉じて、溜め始めるまで進める。
    private func check(_ rig: Rig) throws {
        rig.time.runCurrent()
        #expect(rig.state == .connecting)
        rig.publisher.onFrame(videoFrame(rig.time.monotonicMs(), key: true))
        rig.time.advance(ms: Self.checkMs)
        #expect(rig.state == .delayed)
        let first = try #require(rig.links.first)
        #expect(rig.links.count == 1)
        #expect(first.state.withLock { $0.finished && $0.aborted && $0.sent.isEmpty }, "確かめる接続では、何も送らない")
    }

    @Test func 遅らせるときも_鍵の間違いは始めに分かる() throws {
        let rig = Rig()
        rig.publisher.setDelay(ms: 60_000)
        rig.refuse(.rejected)
        try rig.start()
        rig.time.runCurrent()
        #expect(rig.state == .failed(.rejected))
        #expect(rig.links.count == 1)
    }

    @Test func 遅らせるとき_始めの圏外はつながるまで試し_遅らせた後に断られたらつなぎ直す() throws {
        let rig = Rig()
        rig.publisher.setDelay(ms: 30_000)
        rig.refuse()
        try rig.start()
        rig.time.advance(ms: 20_000)
        #expect(rig.isReconnecting)
        rig.accept()
        rig.publisher.onNetworkChanged()
        rig.time.advance(ms: 2_000)
        #expect(rig.state == .delayed)
        // 確かめた接続が相手側に残っていて、断られることがある。鍵は確かめてあるので、やめない。
        rig.refuse(.rejected)
        feed(rig, seconds: 28)
        #expect(rig.cause == .rejected)
        rig.accept()
        feed(rig, seconds: 30)
        #expect(rig.state.isLive)
        #expect(rig.last.state.withLock { $0.sent.first?.frame.isKeyFrame } == true)
        _ = try rig.stop()
    }

    @Test func 確かめている途中や溜めている途中でも_すぐ終えられる() throws {
        for waitMs: Int64 in [0, 10_000] {
            let rig = Rig()
            rig.publisher.setDelay(ms: 30_000)
            if waitMs == 0 { rig.onOpen { _ in try await rig.time.sleep(ms: 1_000_000) } }
            try rig.start()
            rig.time.advance(ms: waitMs)
            #expect(try rig.stop() < 1_000)
            #expect(rig.state == .idle)
            #expect(rig.links.allSatisfy { $0.state.withLock { $0.aborted } })
        }
    }

    @Test func 遅延のあいだに切れても_溜めた分の続きから送る() throws {
        let rig = Rig()
        rig.publisher.setDelay(ms: 30_000)
        try rig.start()
        try check(rig)
        feed(rig, seconds: 40)
        rig.refuse()
        rig.last.fail(.network)
        feed(rig, seconds: 20)
        #expect(rig.isReconnecting)
        rig.accept()
        rig.publisher.onNetworkChanged()
        feed(rig, seconds: 10)
        let (first, second) = (rig.links[1].state.withLock { $0.sent.map(\.atMs) }, rig.last.state.withLock { $0.sent })
        #expect(second.first?.frame.isKeyFrame == true)
        // 失うのは、次のキーフレームまでの2秒だけ。切れていた20秒は残っている。
        #expect((1...2_000).contains((second.first?.atMs ?? 0) - (first.last ?? 0)))
        #expect((39_000...40_000).contains((second.last?.atMs ?? 0) - Self.checkMs), "追いついて、また30秒の遅れに戻る")
        #expect(rig.publisher.stats.value.network.queuedMs < 1_000)
        #expect(try rig.stop() <= RtmpStreamPublisher.flushMs, "すぐ終えるなら待たない")
    }

    @Test func 数は配信ごとに0から数え_二重の開始と閉じた後の開始は断る() throws {
        let rig = Rig()
        try rig.start()
        #expect(throws: ContractError.self) { try rig.start() }
        rig.time.runCurrent()
        rig.publisher.onFrame(videoFrame(0, key: true))
        rig.last.fail(.network)
        rig.time.runCurrent()
        rig.publisher.onFrame(videoFrame(40))
        rig.time.advance(ms: 1_001)
        let sent = rig.links[0].state.withLock { $0.sent.count }
        #expect(rig.publisher.stats.value.droppedVideoFrames + Int64(sent) == 2)
        _ = try rig.stop()
        try rig.start()
        rig.time.runCurrent()
        #expect(rig.publisher.stats.value.droppedVideoFrames == 0)
        rig.publisher.close()
        #expect(throws: ContractError.self) { try rig.start() }
    }
}

final class Counter: Sendable {
    private let value = Atomic<Int>(0)

    func add() { value.add(1, ordering: .relaxed) }

    var count: Int { value.load(ordering: .relaxed) }
}
