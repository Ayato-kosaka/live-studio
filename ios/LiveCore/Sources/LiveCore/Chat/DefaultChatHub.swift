import Synchronization

/// `ChatHub` の実装。アプリで1つだけ作り、配信のあいだ持っておく（手放すと、取得も画面の更新も止まる）。
///
/// - `stop`・割り当て切れ・認可切れのあと、同じ liveChatId で `start` すると、数も重複の記憶も続きから始まる。
///   受け手に同じ投げ銭を二度渡さないため
/// - 最初に開いたときは、YouTube が直近の履歴（75件までと、上に固定中の投げ銭）を返す。それも受け手に渡る。
///   通知を鳴らす受け手は、`ChatEvent.publishedAtMs` を見て、始める前の分を鳴らさないこと
public final class DefaultChatHub: ChatHub {
    private static let removedMemory = 5_000

    /// 投げ銭・加入は普通のコメントよりずっと少ない。普通のコメントと同じ5万件にすると、1日では埋まらず、終わりまで増え続ける。
    private static let supportMemory = 10_000

    /// 前の回のギフト1つについて、覚え直す連打の数。
    private static let comboMemory = 100

    private struct State {
        var liveChatId: String?
        var fetcher: ChatFetcher?
        var task: Task<Void, Never>?

        /// いま動いている取得の番号。止めた・別の配信に替えた後に届いた古い分を、これで見分けて捨てる。
        var run: Int?
        var lastRun = 0

        var window: DisplayWindow
        var seen: RecentKeys

        /// 投げ銭・加入の記憶は別に持つ。固定中の投げ銭は何時間たっても開き直しで再び届くので、普通のコメントに押し出されると二度鳴る。
        var seenSupport: RecentKeys
        var removedIds = RecentKeys(capacity: DefaultChatHub.removedMemory)

        /// 追放した人と、いつまでに投稿した分を隠すか（壁時計のミリ秒）。
        var blockedUntilMs: [String: Int64] = [:]
        var counts = ChatHubState()

        var subscribers: [Int: SubscriberQueue] = [:]
        var lastSubscriber = 0

        init(_ config: ChatHubConfig) {
            window = DisplayWindow(config: config)
            seen = RecentKeys(capacity: config.dedupeWindow)
            seenSupport = RecentKeys(capacity: min(config.dedupeWindow, DefaultChatHub.supportMemory))
        }

        func isBlocked(_ event: ChatEvent) -> Bool {
            guard let author = event.author, let until = blockedUntilMs[author.channelId] else { return false }
            return event.publishedAtMs <= until
        }

        /// 前の回の分を「もう受け取った」にして、一覧に戻す。
        mutating func restore(_ earlier: EarlierSupport) {
            for event in earlier.events {
                // 連打の途中の回数も、先頭から開き直すと届く。
                if case .gift(let gift) = event {
                    for count in 1...min(max(gift.comboCount, 1), DefaultChatHub.comboMemory) { _ = seenSupport.add("\(gift.id)#\(count)") }
                }
                _ = seenSupport.add(event.dedupeKey)
            }
            for id in earlier.removedIds { _ = removedIds.add(id) }
            window.add(earlier.events.filter { !earlier.removedIds.contains($0.id) }, spreadMs: 0)
        }
    }

    private let clock: any LiveClock
    private let quota: any QuotaLedger
    private let stream: any ChatSource
    private let poll: any ChatSource
    private let config: ChatHubConfig
    private let pacer: QuotaPacer
    private let jitter: @Sendable (Int64) -> Int64

    private let hub: Mutex<State>
    private let maxLagMs = Mutex<Int64?>(nil)
    private let stateSource = StateSource(ChatHubState())
    private let displaySource = StateSource(ChatDisplay())
    private let pinnedSource = StateSource<ChatEvent?>(nil)

    private let hiddenSource = StateSource<[ChatAuthor]>([])

    /// 画面に出すものが変わった印。続けて変わっても1つにまとまる。
    private let dirty: AsyncStream<Void>.Continuation
    private let publisher = Mutex<Task<Void, Never>?>(nil)

    public var state: StateValue<ChatHubState> { stateSource.state }
    public var display: StateValue<ChatDisplay> { displaySource.state }
    public var pinned: StateValue<ChatEvent?> { pinnedSource.state }
    public var hidden: StateValue<[ChatAuthor]> { hiddenSource.state }

    /// 試験で、時刻と実行の順を決めるため。アプリでは nil（OS に任せる）。
    private let executor: (any TaskExecutor)?

    /// `stream` は `streamList`、`poll` は `list` の取得口。
    public convenience init(
        clock: any LiveClock,
        quota: any QuotaLedger,
        stream: any ChatSource,
        poll: any ChatSource,
        config: ChatHubConfig = ChatHubConfig(),
        pacer: QuotaPacer = QuotaPacer(),
        jitter: @escaping @Sendable (Int64) -> Int64 = { Int64.random(in: 0...max($0, 0)) }
    ) {
        self.init(
            clock: clock, quota: quota, stream: stream, poll: poll, config: config, pacer: pacer, jitter: jitter, executor: nil
        )
    }

    package init(
        clock: any LiveClock,
        quota: any QuotaLedger,
        stream: any ChatSource,
        poll: any ChatSource,
        config: ChatHubConfig,
        pacer: QuotaPacer,
        jitter: @escaping @Sendable (Int64) -> Int64,
        executor: (any TaskExecutor)?
    ) {
        self.executor = executor
        self.clock = clock
        self.quota = quota
        self.stream = stream
        self.poll = poll
        self.config = config
        self.pacer = pacer
        self.jitter = jitter
        hub = Mutex(State(config))
        let signals: AsyncStream<Void>
        (signals, dirty) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let intervalMs = config.displayIntervalMs
        let task = Task(executorPreference: executor) { [weak self] in
            for await _ in signals {
                guard let more = self?.publish() else { return }
                if more { self?.dirty.yield() }
                guard (try? await clock.sleep(ms: intervalMs)) != nil else { return }
            }
        }
        publisher.withLock { $0 = task }
    }

    deinit {
        dirty.finish()
        publisher.withLock { $0?.cancel() }
        hub.withLock { $0.task?.cancel() }
    }

    public func batches(subscriber: String) -> ChatBatches {
        let queue = SubscriberQueue(capacity: config.subscriberCapacity)
        let id = hub.withLock { hub in
            hub.lastSubscriber += 1
            hub.subscribers[hub.lastSubscriber] = queue
            return hub.lastSubscriber
        }
        let subscription = Subscription(queue: queue) { [weak self] in
            _ = self?.hub.withLock { $0.subscribers.removeValue(forKey: id) }
        }
        return ChatBatches { [weak self, clock] in
            await subscription.queue.take(nowMs: clock.monotonicMs) { lag in
                self?.maxLagMs.withLock { $0 = max($0 ?? lag, lag) }
            }
        }
    }

    /// 受け手が流れを手放したら外す。
    private final class Subscription: Sendable {
        let queue: SubscriberQueue
        private let leave: @Sendable () -> Void

        init(queue: SubscriberQueue, leave: @escaping @Sendable () -> Void) {
            self.queue = queue
            self.leave = leave
        }

        deinit { leave() }
    }

    /// 前に呼んでから今までの、届いてから受け手が受け取るまでの遅れの最大。1件も渡していなければ nil。
    /// 1秒ごとの計測（`MetricSample.chatLagMs`）に入れる。
    public func takeMaxDeliveryLagMs() -> Int64? {
        maxLagMs.withLock { lag in
            defer { lag = nil }
            return lag
        }
    }

    public func start(liveChatId: String, earlier: EarlierSupport) {
        hub.withLock { hub in
            if hub.liveChatId == liveChatId {
                if hub.run == nil { launch(&hub) }
                return
            }
            hub.task?.cancel()
            // 受け手と、取得の番号・前の取得は引き継ぎ、ほかは初めから。
            var next = State(config)
            next.window.clear()
            next.restore(earlier)
            next.subscribers = hub.subscribers
            next.lastSubscriber = hub.lastSubscriber
            next.lastRun = hub.lastRun
            next.task = hub.task
            next.liveChatId = liveChatId
            next.fetcher = ChatFetcher(
                liveChatId: liveChatId, stream: stream, poll: poll, quota: quota, clock: clock, pacer: pacer, jitter: jitter
            )
            hub = next
            pinnedSource.send(nil)
            hiddenSource.send([])
            launch(&hub)
        }
        dirty.yield()
    }

    private func launch(_ hub: inout State) {
        guard let fetcher = hub.fetcher else { return }
        hub.lastRun += 1
        let run = hub.lastRun
        hub.run = run
        setConnection(.connecting, hub.counts.sourceKind, 0, &hub)
        let listener = ChatFetcher.Listener(
            onStatus: { [weak self] connection, kind, intervalMs in
                self?.ifCurrent(run) { self?.setConnection(connection, kind, intervalMs, &$0) }
            },
            onPage: { [weak self] page in
                self?.ifCurrent(run) { self?.ingest(page, &$0) }
            }
        )
        let previous = hub.task
        hub.task = Task(executorPreference: executor) { [weak self] in
            // 続きの位置を2つの取得が同時に触らないように、前のが片づくのを待つ。
            await previous?.value
            guard let reason = try? await fetcher.run(listener) else { return }
            self?.ifCurrent(run) { hub in
                hub.run = nil
                self?.setConnection(reason, hub.counts.sourceKind, 0, &hub)
            }
        }
    }

    public func stop() {
        hub.withLock { hub in
            hub.task?.cancel()
            hub.run = nil
            setConnection(.stopped, hub.counts.sourceKind, 0, &hub)
        }
    }

    @discardableResult
    public func pin(eventId: String) -> Bool {
        hub.withLock { hub in
            guard let event = hub.window.find(eventId) else { return false }
            pinnedSource.send(event)
            return true
        }
    }

    public func unpin() {
        hub.withLock { _ in pinnedSource.send(nil) }
    }

    public func removeLocally(eventId: String) {
        hub.withLock { removeEvent(eventId, &$0) }
        dirty.yield()
    }

    public func removeAuthorLocally(channelId: String) {
        // 期限を付けずに隠すと、YouTube からの知らせの方が先に届いていたとき、解除した後もずっと隠れる。
        let now = clock.epochMs()
        hub.withLock { blockAuthor(channelId, untilMs: now, &$0) }
        dirty.yield()
    }

    public func hideAuthor(_ author: ChatAuthor) {
        hub.withLock { hub in
            hiddenSource.send([author] + hiddenSource.value.filter { $0.channelId != author.channelId })
            hub.window.removeAll { $0.author?.channelId == author.channelId }
            if pinnedSource.value?.author?.channelId == author.channelId { pinnedSource.send(nil) }
        }
        dirty.yield()
    }

    public func showAuthor(channelId: String) {
        hub.withLock { _ in hiddenSource.send(hiddenSource.value.filter { $0.channelId != channelId }) }
    }

    private func ifCurrent(_ run: Int, _ action: (inout State) -> Void) {
        hub.withLock { hub in
            if hub.run == run { action(&hub) }
        }
    }

    private func ingest(_ page: ChatPage, _ hub: inout State) {
        let fresh = page.events.filter { event in
            event.isSupport ? hub.seenSupport.add(event.dedupeKey) : hub.seen.add(event.dedupeKey)
        }
        let now = clock.monotonicMs()
        for queue in hub.subscribers.values { queue.offer(fresh, nowMs: now) }

        let hidden = Set(hiddenSource.value.map(\.channelId))
        var visible: [ChatEvent] = []
        visible.reserveCapacity(fresh.count)
        for event in fresh {
            switch event {
            case .deleted(let deleted):
                visible.removeAll { $0.id == deleted.id }
                removeEvent(deleted.id, &hub)
            case .userBanned(let banned):
                visible.removeAll { $0.author?.channelId == banned.bannedChannelId }
                // 追放中は投稿できないので、追放より後の投稿が届いたら、時間切れか解除で戻ってきた人。隠し続けない。
                blockAuthor(banned.bannedChannelId, untilMs: banned.publishedAtMs, &hub)
            default:
                let isHidden = !hidden.isEmpty && event.author.map { hidden.contains($0.channelId) } ?? false
                if !hub.removedIds.contains(event.id) && !hub.isBlocked(event) && !isHidden { visible.append(event) }
            }
        }
        hub.window.add(visible, spreadMs: page.pollingIntervalMs ?? 0)
        hub.counts.received += Int64(fresh.count)
        hub.counts.receivedSupport += Int64(fresh.count(where: \.isSupport))
        hub.counts.duplicates += Int64(page.events.count - fresh.count)
        dirty.yield()
    }

    private func removeEvent(_ eventId: String, _ hub: inout State) {
        _ = hub.removedIds.add(eventId)
        hub.window.removeAll { $0.id == eventId }
        if pinnedSource.value?.id == eventId { pinnedSource.send(nil) }
    }

    private func blockAuthor(_ channelId: String, untilMs: Int64, _ hub: inout State) {
        hub.blockedUntilMs[channelId] = untilMs
        hub.window.removeAll { $0.author?.channelId == channelId && $0.publishedAtMs <= untilMs }
        if let pinned = pinnedSource.value, hub.isBlocked(pinned) { pinnedSource.send(nil) }
    }

    /// つながり方の変化はすぐ知らせる。件数だけの変化は `publish` にまとめる。
    private func setConnection(_ connection: ChatConnection, _ kind: ChatSourceKind?, _ intervalMs: Int64, _ hub: inout State) {
        hub.counts.connection = connection
        hub.counts.sourceKind = kind
        hub.counts.currentIntervalMs = intervalMs
        hub.counts.quotaRemaining = quota.remaining()
        let shown = stateSource.value
        if shown.connection != connection || shown.sourceKind != kind {
            stateSource.send(hub.counts)
        } else {
            dirty.yield()
        }
    }

    /// 画面に出す値をまとめて更新する。まだ出し切れていなければ true。
    private func publish() -> Bool {
        hub.withLock { hub in
            let events = hub.window.tick()
            let before = displaySource.value
            if events != nil || before.skippedTexts != hub.window.skippedTexts {
                displaySource.send(ChatDisplay(events: events ?? before.events, skippedTexts: hub.window.skippedTexts))
            }
            stateSource.send(hub.counts)
            return hub.window.hasPending
        }
    }
}
