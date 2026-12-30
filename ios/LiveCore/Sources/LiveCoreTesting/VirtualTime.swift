import LiveCore
import Synchronization

/// 仮想の時刻。実際には待たずに、時刻と実行の順を試験が決める（Kotlin の `TestScope` にあたる）。
///
/// `executorPreference` にこれを渡した Task だけを、呼んだスレッドの上で1つずつ動かす。
/// 動くものが無くなってから時刻を進めるので、何度流しても同じ結果になる。
public final class VirtualTime: LiveClock, TaskExecutor {
    private struct Sleeper {
        let atMs: Int64
        let id: Int
        let wake: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var nowMs: Int64 = 0
        var jobs: [UnownedJob] = []
        var sleepers: [Sleeper] = []
        var lastID = 0
    }

    private let startEpochMs: Int64
    private let state = Mutex(State())

    public init(startEpochMs: Int64 = 1_798_624_800_000) {
        self.startEpochMs = startEpochMs
    }

    public func monotonicMs() -> Int64 { state.withLock { $0.nowMs } }

    public func epochMs() -> Int64 { startEpochMs + monotonicMs() }

    public func sleep(ms: Int64) async throws {
        try Task.checkCancellation()
        guard ms > 0 else { return }
        let id = state.withLock { state in
            state.lastID += 1
            return state.lastID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { wake in
                let cancelled = state.withLock { state in
                    if Task.isCancelled { return true }
                    state.sleepers.append(Sleeper(atMs: state.nowMs + ms, id: id, wake: wake))
                    return false
                }
                if cancelled { wake.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = state.withLock { state in
                state.sleepers.firstIndex { $0.id == id }.map { state.sleepers.remove(at: $0) }
            }
            sleeper?.wake.resume(throwing: CancellationError())
        }
    }

    public func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        state.withLock { $0.jobs.append(job) }
    }

    /// 時刻を進めずに、いま動けるものを全部動かす。
    public func runCurrent() {
        while true {
            let jobs = state.withLock { state in
                defer { state.jobs = [] }
                return state.jobs
            }
            if jobs.isEmpty { return }
            for job in jobs { job.runSynchronously(on: asUnownedTaskExecutor()) }
        }
    }

    /// 途中で起きるものを時刻の順に起こしながら、`ms` だけ進める。
    public func advance(ms: Int64) {
        runCurrent()
        let target = monotonicMs() + ms
        while true {
            let next = state.withLock { state -> Sleeper? in
                let due = state.sleepers.indices.min {
                    (state.sleepers[$0].atMs, state.sleepers[$0].id) < (state.sleepers[$1].atMs, state.sleepers[$1].id)
                }
                guard let due, state.sleepers[due].atMs <= target else {
                    state.nowMs = target
                    return nil
                }
                let sleeper = state.sleepers.remove(at: due)
                state.nowMs = sleeper.atMs
                return sleeper
            }
            guard let next else { return }
            next.wake.resume()
            runCurrent()
        }
    }

    /// この時刻の上で動く Task を始める。
    @discardableResult
    public func launch(_ body: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        Task(executorPreference: self, operation: body)
    }

    /// `body` を最後まで動かして結果を返す。待ちに入ったら、その分だけ時刻を進める。
    public func run<Value: Sendable>(_ body: @escaping @Sendable () async throws -> Value) throws -> Value {
        let result = Mutex<Result<Value, any Error>?>(nil)
        launch {
            do {
                let value = try await body()
                result.withLock { $0 = .success(value) }
            } catch {
                result.withLock { $0 = .failure(error) }
            }
        }
        runCurrent()
        while true {
            if let done = result.withLock({ $0 }) { return try done.get() }
            guard let next = state.withLock({ state in state.sleepers.map(\.atMs).min().map { $0 - state.nowMs } }) else {
                throw ContractError("待つものが無いのに終わらない")
            }
            advance(ms: next)
        }
    }
}
