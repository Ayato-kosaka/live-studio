import Foundation
import LiveCore
import Synchronization

/// RTMP(S) で送る `StreamPublisher`。
///
/// ```
/// onFrame → （遅延を頼まれたときだけ DelayLine）→ SendQueue（待たない・古い映像を捨てる）→ 送るタスク → RtmpLink（接続1本）
///                                                                          └ 切れたら Backoff の間隔でつなぎ直す
/// ```
public final class RtmpStreamPublisher: StreamPublisher {
    /// 1回の接続を待つ長さ。細い回線での暗号化の握手まで入る。
    static let openTimeoutMs: Int64 = 15_000
    /// 書き込みがこれだけ少しも進まなければ、切れたとみなす。
    static let blockedLimitMs: Int64 = 8_000
    static let hurryMs: Int64 = 3_000
    static let hurryWindowMs: Int64 = 30_000
    static let stableMs: Int64 = 10_000
    static let watchMs: Int64 = 500
    /// 終了のとき、残りを送り切るまで待つ長さ。
    static let flushMs: Int64 = 3_000
    static let closeWaitMs: Int64 = 1_000
    /// 遅らせているとき、最初の絵を出す時刻のこれだけ前につなぐ。何も送らない接続は、相手に切られることがある。
    static let delayedOpenMs: Int64 = 5_000
    /// 遅らせているとき、送信待ちに移しておく長さ。残りは `DelayLine` が持つ（送信待ちは、長くなると映像を捨てるため）。
    private static let delayedQueueMs: Int64 = 1_000
    private static let delayTickMs: Int64 = 50

    private struct Life {
        var job: Task<Void, Never>?
        var generation = 0
        var stopping = false
        var closed = false
    }

    private let clock: any LiveClock
    private let links: PublishLinkFactory
    private let random: @Sendable () -> Double
    private let executor: (any TaskExecutor)?
    private let queue: SendQueue
    /// 遅らせていなければ nil で、何もしない。
    private let delay = Mutex<DelayLine?>(nil)
    private let delayMs = Atomic<Int64>(0)
    /// 遅らせる前に、鍵と回線を確かめ終えたか。それまでに届いた絵と音は溜めない。
    private let checked = Atomic<Bool>(false)
    private let bytesSent = Atomic<Int64>(0)
    private let life = Mutex(Life())

    /// 回線が変わった回数。待っている側は、自分が見始めた後に増えたかだけを見る。
    private let networkChanges = StateSource<Int64>(0)
    private let stateSource = StateSource<PublishState>(.idle)
    private let statsSource: StateSource<PublishStats>
    private let keyFrameContinuation: AsyncStream<Void>.Continuation

    public let keyFrameRequests: AsyncStream<Void>
    public var state: StateValue<PublishState> { stateSource.state }
    public var stats: StateValue<PublishStats> { statsSource.state }

    /// 証明書の確認は `channels` の側（iPhone では OS の決まり）に任せる。
    public convenience init(clock: any LiveClock, channels: any ByteChannelFactory) {
        self.init(
            clock: clock,
            links: { RtmpLink(clock: clock, channels: channels, onBytesSent: $0) },
            random: { Double.random(in: 0...1) },
            limits: QueueLimits()
        )
    }

    init(
        clock: any LiveClock,
        links: @escaping PublishLinkFactory,
        random: @escaping @Sendable () -> Double,
        limits: QueueLimits,
        executor: (any TaskExecutor)? = nil
    ) {
        self.clock = clock
        self.links = links
        self.random = random
        self.executor = executor
        queue = SendQueue(limits: limits)
        statsSource = StateSource(PublishStats(
            network: NetworkInput(atMs: clock.monotonicMs(), connected: false, queuedMs: 0, queuedBytes: 0, sentKbps: 0)
        ))
        (keyFrameRequests, keyFrameContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        life.withLock { $0.job }?.cancel()
        keyFrameContinuation.finish()
    }

    public func onVideoFormat(_ format: VideoFormat) {
        if !hold(.video(format)) { queue.setVideoFormat(format) }
    }

    public func onAudioFormat(_ format: AudioFormat) {
        if !hold(.audio(format)) { queue.setAudioFormat(format) }
    }

    public func onFrame(_ frame: EncodedFrame) {
        if hold(.frame(frame)) { return }
        if queue.offer(frame) { keyFrameContinuation.yield() }
    }

    /// 遅らせているなら溜める。そうでなければ false。
    private func hold(_ item: DelayLine.Item) -> Bool {
        delay.withLock { line in
            guard line != nil else { return false }
            if !checked.load(ordering: .acquiring) {
                // 形は、確かめる接続と最初の絵に要るので、送信待ちに覚えさせる。
                if case .frame = item { return true }
                return false
            }
            line?.append(item, nowMs: clock.monotonicMs(), keepAudio: stateSource.value.isLive)
            return true
        }
    }

    public func setDelay(ms: Int64) { delayMs.store(min(max(ms, 0), 60_000), ordering: .relaxed) }

    public func drainDelay() async {
        while delay.withLock({ $0?.isEmpty == false }), life.withLock({ !$0.stopping }) {
            if case .failed = stateSource.value { return }
            guard (try? await clock.sleep(ms: Self.delayTickMs)) != nil else { return }
        }
    }

    public func onNetworkChanged() { networkChanges.send(networkChanges.value + 1) }

    public func start(_ target: PublishTarget, policy: ReconnectPolicy) throws {
        try life.withLock { life in
            guard !life.closed else { throw ContractError("閉じた後は使えない") }
            switch stateSource.value {
            case .idle, .failed: break
            default: throw ContractError("既に始まっている")
            }
            life.job?.cancel()
            life.stopping = false
            life.generation += 1
            bytesSent.store(0, ordering: .relaxed)
            queue.reset()
            let ms = delayMs.load(ordering: .relaxed)
            delay.withLock {
                checked.store(false, ordering: .releasing)
                $0 = ms > 0 ? DelayLine(delayMs: ms) : nil
            }
            stateSource.send(.connecting)
            report(sentKbps: 0, connected: false)
            life.job = launch { [weak self] in await self?.run(target, policy) }
        }
    }

    private func launch(_ body: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        Task(executorPreference: executor, operation: body)
    }

    private func run(_ target: PublishTarget, _ policy: ReconnectPolicy) async {
        let ticker = launch { [weak self] in await self?.reportEverySecond() }
        let feeder = delay.withLock { $0 != nil } ? launch { [weak self] in await self?.feedDelayed() } : nil
        var session = PublishSession(target: target, policy: policy, publisher: self, random: random)
        let end = try? await session.run()
        ticker.cancel()
        feeder?.cancel()
        await ticker.value
        await feeder?.value
        delay.withLock { $0 = nil }
        queue.pause()
        if Task.isCancelled { return }
        report(sentKbps: 0, connected: false)
        if let end { stateSource.send(.failed(end)) }
    }

    public func stop() async {
        // 呼んだ側が途中でやめても、接続を残したままにしない。待つ長さには上限がある。
        await launch { await self.finishJob() }.value
    }

    private func finishJob() async {
        let (job, generation) = life.withLock { life in
            life.stopping = true
            queue.close()
            return (life.job, life.generation)
        }
        if let job {
            if stateSource.value.isLive {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await job.value }
                    group.addTask { [clock] in try? await clock.sleep(ms: Self.flushMs) }
                    await group.next()
                    group.cancelAll()
                    job.cancel()
                }
            }
            job.cancel()
            await job.value
        }
        life.withLock { life in
            // 待っているあいだに次の配信が始まっていたら、その状態を消さない。
            guard life.generation == generation else { return }
            queue.pause()
            report(sentKbps: 0, connected: false)
            stateSource.send(.idle)
        }
    }

    public func close() {
        life.withLock { life in
            life.closed = true
            life.stopping = true
            life.job?.cancel()
            queue.close()
            queue.pause()
            stateSource.send(.idle)
        }
        keyFrameContinuation.finish()
    }

    /// 溜めた分を、時刻が来たものから送信待ちに移す。切れているあいだは移さず、つながったら続きから出す。
    private func feedDelayed() async {
        while (try? await clock.sleep(ms: Self.delayTickMs)) != nil {
            while stateSource.value.isLive, queue.size().ms < Self.delayedQueueMs,
                let item = delay.withLock({ $0?.pop(nowMs: clock.monotonicMs()) })
            {
                switch item {
                case .video(let format): queue.setVideoFormat(format)
                case .audio(let format): queue.setAudioFormat(format)
                case .frame(let frame): _ = queue.offer(frame)
                }
            }
        }
    }

    fileprivate var isDelayed: Bool { delay.withLock { $0 != nil } }

    /// 確かめ終えた。いまからの絵と音を溜め始める。
    fileprivate func startHolding() {
        delay.withLock { _ in checked.store(true, ordering: .releasing) }
        askKeyFrame()
        send(.delayed)
    }

    /// 遅らせているなら、最初の絵を出す時刻が近づくまで待つ。
    fileprivate func waitForDelayed() async throws {
        while true {
            let (delayed, next) = delay.withLock { ($0 != nil, $0?.nextAtMs) }
            if !delayed || next.map({ $0 - clock.monotonicMs() <= Self.delayedOpenMs }) ?? false || isStopping { return }
            try await clock.sleep(ms: Self.delayTickMs)
        }
    }

    private func reportEverySecond() async {
        var lastBytes: Int64 = 0
        var lastAtMs = clock.monotonicMs()
        while (try? await clock.sleep(ms: 1_000)) != nil {
            let now = clock.monotonicMs()
            let total = bytesSent.load(ordering: .relaxed)
            let kbps = (total - lastBytes) * 8 / max(1, now - lastAtMs)
            lastBytes = total
            lastAtMs = now
            report(sentKbps: Int(kbps), connected: stateSource.value.isLive)
            // 頼んだことが符号化器に届かなかったときのために、来るまで頼み続ける。
            // 遅らせているときは、いま頼んでも出るのは先なので、溜めた中の次のキーフレームを待つ。
            if queue.needsKeyFrame, delay.withLock({ $0 == nil }) { keyFrameContinuation.yield() }
        }
    }

    private func report(sentKbps: Int, connected: Bool) {
        var size = queue.size()
        var dropped = queue.droppedVideo
        delay.withLock { line in
            guard let line else { return }
            size.ms += line.lateMs(nowMs: clock.monotonicMs())
            dropped += line.droppedVideo
        }
        statsSource.send(PublishStats(
            network: NetworkInput(
                atMs: clock.monotonicMs(),
                connected: connected,
                queuedMs: size.ms,
                queuedBytes: size.bytes,
                sentKbps: sentKbps,
                droppedVideoFrames: dropped
            ),
            bytesSent: bytesSent.load(ordering: .relaxed),
            droppedVideoFrames: dropped,
            droppedAudioFrames: queue.droppedAudio
        ))
    }
}

/// 配信1回。つなぎ直しをまたいで続くもの（時刻・回数・間隔）をここに持つ。
private struct PublishSession {
    private typealias Limits = RtmpStreamPublisher

    private let target: PublishTarget
    private let policy: ReconnectPolicy
    private let publisher: RtmpStreamPublisher
    private let clock: any LiveClock
    private var timeline = Timeline()
    private var backoff: Backoff
    /// 1度でもつながったか。つながったあとに断られたら、鍵の間違いとは見ない。
    private var everLive = false
    /// 送るための接続が、1度でもつながったか。
    private var linked = false
    private var reconnects = 0
    private var lostAtMs: Int64?
    private var attempt = 0

    init(target: PublishTarget, policy: ReconnectPolicy, publisher: RtmpStreamPublisher, random: @escaping @Sendable () -> Double) {
        self.target = target
        self.policy = policy
        self.publisher = publisher
        clock = publisher.sessionClock
        backoff = Backoff(policy, random: random)
    }

    /// 終わるまで続ける。利用者が終えたら nil、続けられなくなったら理由を返す。取り消されたら投げる。
    mutating func run() async throws -> PublishFailure? {
        // 遅らせるときは、先に1回だけつないで閉じ、鍵と回線を確かめる。間違いに気づくのが、遅らせた後にならないようにする。
        var checking = publisher.isDelayed
        while true {
            let changesAtStart = publisher.changes
            let result = checking ? try await checkOnce(changesAtStart) : try await connectOnce(changesAtStart)
            if checking, result == nil, !publisher.isStopping {
                checking = false
                everLive = true
                lostAtMs = nil
                attempt = 0
                backoff.reset()
                publisher.startHolding()
                try await publisher.waitForDelayed()
                if publisher.isStopping { return nil }
                continue
            }
            guard let failure = result else { return nil }
            if publisher.isStopping { return nil }
            if !everLive, failure == .rejected { return failure }

            let lostAt = lostAtMs ?? clock.monotonicMs()
            lostAtMs = lostAt
            var wait = backoff.next()
            if let limit = policy.giveUpAfterMs {
                let left = lostAt + limit - clock.monotonicMs()
                if left <= 0 { return .gaveUp }
                wait = min(wait, left)
            }
            attempt += 1
            publisher.send(.reconnecting(lostAtMs: lostAt, attempt: attempt, nextAttemptAtMs: clock.monotonicMs() + wait, cause: failure))
            let changed = try await publisher.waitForNetworkChange(since: changesAtStart, ms: wait)
            // 回線が変わったら、前の回線で延びた間隔は当てにならない。
            if changed { backoff.reset() }
            publisher.send(.reconnecting(lostAtMs: lostAt, attempt: attempt, nextAttemptAtMs: nil, cause: failure))
        }
    }

    /// つながるかだけを確かめて閉じる。何も送らないので、相手の配信は始まらない。つながったら nil。
    private func checkOnce(_ changesAtStart: Int64) async throws -> PublishFailure? {
        let link = publisher.makeLink()
        defer { link.abort() }
        do {
            try await withTaskCancellationHandler {
                try await open(link, changesAtStart)
                // 終わりを告げ、相手が閉じるのを少しだけ待つ。残った接続のせいで、次の接続が断られないようにする。
                try? await link.finish()
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { try? await link.readUntilClosed() }
                    group.addTask { [clock] in try? await clock.sleep(ms: Limits.closeWaitMs) }
                    await group.next()
                    link.abort()
                    group.cancelAll()
                }
            } onCancel: {
                link.abort()
            }
            try Task.checkCancellation()
            return nil
        } catch {
            try Task.checkCancellation()
            return PublishError(error).failure
        }
    }

    /// 1回つなぎ、切れるまで送る。利用者が終えたら nil。
    private mutating func connectOnce(_ changesAtStart: Int64) async throws -> PublishFailure? {
        let link = publisher.makeLink()
        var liveSinceMs: Int64?
        defer {
            publisher.sendQueue.pause()
            link.abort()
            // つながってすぐ切れるのをくり返す相手には、間隔を延ばし続ける。しばらく送れていたら、新しい切断として数え直す。
            if let liveSinceMs, clock.monotonicMs() - liveSinceMs >= Limits.stableMs {
                lostAtMs = nil
                attempt = 0
                backoff.reset()
            }
        }
        do {
            return try await withTaskCancellationHandler {
                try await open(link, changesAtStart)
                if linked { reconnects += 1 }
                everLive = true
                linked = true
                publisher.sendQueue.resume()
                publisher.askKeyFrame()
                let now = clock.monotonicMs()
                liveSinceMs = now
                publisher.send(.live(sinceMs: now, reconnects: reconnects))
                timeline = try await stayLive(link, changesAtStart, timeline)
                return nil
            } onCancel: {
                link.abort()
            }
        } catch let lost as LostLink {
            timeline = lost.timeline
            try Task.checkCancellation()
            return lost.error.failure
        } catch {
            try Task.checkCancellation()
            return PublishError(error).failure
        }
    }

    private func open(_ link: any PublishLink, _ changesAtStart: Int64) async throws {
        let (target, publisher, clock) = (target, publisher, clock)
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                try await link.open(target, codec: publisher.sendQueue.codec)
                return true
            }
            group.addTask {
                try await clock.sleep(ms: Limits.openTimeoutMs)
                throw PublishError(.network, "timeout")
            }
            group.addTask {
                // つないでいる途中で回線が変わったら、前の回線での返事を長くは待たない。
                guard try await publisher.waitForNetworkChange(since: changesAtStart, ms: Limits.openTimeoutMs) else { return false }
                try await clock.sleep(ms: Limits.hurryMs)
                throw PublishError(.network, "network-changed")
            }
            do {
                while let opened = try await group.next(), !opened {}
                group.cancelAll()
            } catch {
                // 待っている `open` を起こす。起こさないと、このまとまりが終わらない。
                link.abort()
                group.cancelAll()
                throw error
            }
        }
    }

    /// 送っている途中で切れた。それまでの時刻の続きを、次の接続に渡す。
    private struct LostLink: Error {
        let error: PublishError
        let timeline: Timeline
    }

    private final class SharedTimeline: Sendable {
        let value: Mutex<Timeline>

        init(_ timeline: Timeline) { value = Mutex(timeline) }
    }

    private enum Part { case sent, readerDone, waited }

    private func stayLive(_ link: any PublishLink, _ changesAtStart: Int64, _ timeline: Timeline) async throws -> Timeline {
        let (publisher, clock) = (publisher, clock)
        let shared = SharedTimeline(timeline)
        do {
            try await withThrowingTaskGroup(of: Part.self) { group in
                group.addTask {
                    try await link.readUntilClosed()
                    return .readerDone
                }
                group.addTask {
                    try await Self.watch(link, publisher, clock, changesAtStart)
                    return .waited
                }
                group.addTask {
                    try await Self.pump(link, publisher, clock, shared)
                    try await link.finish()
                    return .sent
                }
                do {
                    while let part = try await group.next() {
                        if part == .sent {
                            // 相手が受け取り終えて閉じるのを待つ。先に閉じると、送った最後の分が捨てられることがある。
                            group.addTask {
                                try? await clock.sleep(ms: Limits.closeWaitMs)
                                return .waited
                            }
                        } else {
                            break
                        }
                    }
                    link.abort()
                    group.cancelAll()
                    // 閉じたことで出る失敗は、もう終わったものなので見ない。
                    while let _ = await group.nextResult() {}
                } catch {
                    link.abort()
                    group.cancelAll()
                    throw error
                }
            }
            return shared.value.withLock { $0 }
        } catch {
            throw LostLink(error: PublishError(error), timeline: shared.value.withLock { $0 })
        }
    }

    /// 順に送る。終わりの合図の後、出し切ったら返る。
    private static func pump(
        _ link: any PublishLink, _ publisher: RtmpStreamPublisher, _ clock: any LiveClock, _ timeline: SharedTimeline
    ) async throws {
        var video: SendQueue.Versioned<VideoFormat>?
        var audio: SendQueue.Versioned<AudioFormat>?
        while let item = try await publisher.sendQueue.take() {
            let frame = item.frame
            let atMs = timeline.value.withLock { $0.map(frame.kind, ptsUs: frame.ptsUs, nowMs: clock.monotonicMs()) }
            let newVideo = frame.kind == .video && item.video?.version != video?.version ? item.video : nil
            let newAudio = item.audio?.version != audio?.version ? item.audio : nil
            if newVideo != nil || newAudio != nil {
                video = newVideo ?? video
                audio = newAudio ?? audio
                try await link.sendFormats(
                    video: video?.value, audio: audio?.value, newVideo: newVideo?.value, newAudio: newAudio?.value, timestampMs: atMs
                )
            }
            try await link.sendFrame(frame, codec: video?.value.codec ?? .h264, timestampMs: atMs)
            publisher.sendQueue.sent()
        }
    }

    /// 切れたと知らせてこない切れ方を見つける。圏外になっても、書き込みは詰まるだけで失敗しない。投げるまで返らない。
    private static func watch(
        _ link: any PublishLink, _ publisher: RtmpStreamPublisher, _ clock: any LiveClock, _ changesAtStart: Int64
    ) async throws {
        var seen = changesAtStart
        var hurryUntilMs = Int64.min
        while true {
            _ = try await publisher.waitForNetworkChange(since: seen, ms: Limits.watchMs)
            let now = clock.monotonicMs()
            if publisher.changes != seen {
                seen = publisher.changes
                if link.isGone { throw PublishError(.network, "address-gone") }
                // 前の回線がまだ使えることもあるので、すぐには切らない。しばらくのあいだ、詰まりを厳しく見る。
                hurryUntilMs = now + Limits.hurryWindowMs
            }
            let limit = now < hurryUntilMs ? Limits.hurryMs : Limits.blockedLimitMs
            if link.blockedMs() >= limit { throw PublishError(.network, "blocked") }
            if publisher.sendQueue.isAudioTooLate { throw PublishError(.network, "too-slow") }
        }
    }
}

/// `PublishSession` に見せる分。
extension RtmpStreamPublisher {
    fileprivate var sessionClock: any LiveClock { clock }
    fileprivate var sendQueue: SendQueue { queue }
    fileprivate var changes: Int64 { networkChanges.value }
    fileprivate var isStopping: Bool { life.withLock { $0.stopping } }

    fileprivate func send(_ state: PublishState) {
        // 終わりを告げられた後の途中の状態で、`.idle` を上書きしない。
        life.withLock { if !$0.closed { stateSource.send(state) } }
    }

    fileprivate func askKeyFrame() { keyFrameContinuation.yield() }

    fileprivate func makeLink() -> any PublishLink {
        links { [weak self] in self?.bytesSent.add(Int64($0), ordering: .relaxed) }
    }

    /// 回線が変わるか、`ms` たつまで待つ。変わったら true。
    fileprivate func waitForNetworkChange(since seen: Int64, ms: Int64) async throws -> Bool {
        let values = networkChanges.state.values()
        return try await withThrowingTaskGroup(of: Bool.self) { [clock] group in
            group.addTask {
                for await value in values where value != seen { return true }
                try Task.checkCancellation()
                return false
            }
            group.addTask {
                try await clock.sleep(ms: ms)
                return false
            }
            defer { group.cancelAll() }
            return try await group.next() ?? false
        }
    }
}
