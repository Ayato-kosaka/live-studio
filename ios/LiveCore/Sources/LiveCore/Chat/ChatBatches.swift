import Synchronization

/// 受け手1つぶんの束の流れ（`ChatHub.batches`）。読むのをやめて手放すと、窓口から外れる。
public struct ChatBatches: AsyncSequence, Sendable {
    public typealias Element = ChatBatch
    public typealias Failure = Never

    private let pull: @Sendable () async -> ChatBatch?

    /// `next` は次の束を返す。もう無い・取り消されたら nil。
    public init(next: @escaping @Sendable () async -> ChatBatch?) {
        pull = next
    }

    public struct AsyncIterator: AsyncIteratorProtocol {
        fileprivate let pull: @Sendable () async -> ChatBatch?

        public mutating func next() async -> ChatBatch? { await pull() }

        public mutating func next(isolation actor: isolated (any Actor)?) async -> ChatBatch? { await pull() }
    }

    public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(pull: pull) }
}

/// 受け手1つぶんの渡し待ち。`offer` は待たないので、受け手が遅くても、入れる側とほかの受け手は止まらない。
/// `capacity` を超えたら古い普通のコメントから捨てる。投げ銭・加入・削除・追放は捨てない。
final class SubscriberQueue: Sendable {
    private struct State {
        var events: [ChatEvent] = []
        var texts = 0
        var missed: Int64 = 0
        var oldestAtMs: Int64 = 0
        var nextWaiter = 0
        var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    }

    /// 溢れたとき、1件ごとに詰めずにまとめて捨てるための余り。上限を超えて持つのは、最大でこの数だけ。
    private static let slack = 1_024

    private let capacity: Int
    private let state = Mutex(State())

    init(capacity: Int) {
        self.capacity = capacity
    }

    func offer(_ events: [ChatEvent], nowMs: Int64) {
        if events.isEmpty { return }
        let waiters = state.withLock { state in
            if state.events.isEmpty { state.oldestAtMs = nowMs }
            state.events += events
            state.texts += events.count(where: \.isText)
            if state.events.count > capacity + Self.slack { trim(&state) }
            defer { state.waiters = [:] }
            return state.waiters
        }
        for waiter in waiters.values { waiter.resume() }
    }

    /// 溜まっている分を全部取り出す。無ければ届くまで待つ。取り消されたら nil。`onLag` に、いちばん古い分が待った時間を渡す。
    func take(nowMs: () -> Int64, onLag: (Int64) -> Void) async -> ChatBatch? {
        while !Task.isCancelled {
            let taken = state.withLock { state -> (ChatBatch, Int64)? in
                if state.events.isEmpty { return nil }
                trim(&state)
                let batch = ChatBatch(events: state.events, missedTexts: state.missed)
                state.events = []
                state.texts = 0
                state.missed = 0
                return (batch, state.oldestAtMs)
            }
            if let (batch, oldestAtMs) = taken {
                onLag(nowMs() - oldestAtMs)
                return batch
            }
            await arrival()
        }
        return nil
    }

    private func trim(_ state: inout State) {
        let excess = min(state.events.count - capacity, state.texts)
        guard excess > 0 else { return }
        state.events.dropOldestTexts(excess)
        state.texts -= excess
        state.missed += Int64(excess)
    }

    /// 何か届くか、取り消されるまで待つ。
    private func arrival() async {
        let id = state.withLock { state in
            state.nextWaiter += 1
            return state.nextWaiter
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let ready = state.withLock { state in
                    if !state.events.isEmpty || Task.isCancelled { return true }
                    state.waiters[id] = continuation
                    return false
                }
                if ready { continuation.resume() }
            }
        } onCancel: {
            state.withLock { $0.waiters.removeValue(forKey: id) }?.resume()
        }
    }
}

extension [ChatEvent] {
    /// 古い普通のコメントから `count` 件を捨てる。並びは変えない。
    mutating func dropOldestTexts(_ count: Int) {
        var left = count
        removeAll { event in
            guard left > 0, event.isText else { return false }
            left -= 1
            return true
        }
    }
}
