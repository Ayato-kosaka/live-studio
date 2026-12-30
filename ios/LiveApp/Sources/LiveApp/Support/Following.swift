import LiveCore

/// 並行に走らせる仕事の始め方。試験では、時刻と実行の順を決められる `executor` を渡す（アプリでは nil で、OS に任せる）。
struct Spawner: Sendable {
    let executor: (any TaskExecutor)?

    @discardableResult
    func callAsFunction(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        Task(executorPreference: executor, operation: work)
    }

    /// 呼んだ側が取り消されていても、最後まで続ける。片づけに使う。
    func toTheEnd(_ work: @escaping @Sendable () async -> Void) async {
        await callAsFunction(work).value
    }
}

/// 変わったことだけを知らせる口。種類の違う `StateValue` を、まとめて見張るために使う。
struct Changes: Sendable {
    let watch: @Sendable (_ changed: @Sendable () -> Void) async -> Void

    /// どれかが変わるたびに1つ流す。続けて変わったら1つにまとまるので、受けた側は毎回いまの値を読む。最初に必ず1つ流れる。
    static func any(of sources: [Changes], spawn: Spawner) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { output in
            let tasks = sources.map { source in
                spawn { await source.watch { output.yield() } }
            }
            output.onTermination = { _ in tasks.forEach { $0.cancel() } }
        }
    }
}

extension StateValue {
    var changes: Changes {
        Changes { [self] changed in
            for await _ in values() { changed() }
        }
    }

    /// `condition` を満たす値になるまで待つ。
    func first(where condition: (Value) -> Bool) async throws -> Value {
        for await value in values() where condition(value) { return value }
        throw CancellationError()
    }
}

/// `ms` のうちに終わらなければ取り消して nil。
func withTimeout<Value: Sendable>(
    ms: Int64, clock: any LiveClock, _ work: @escaping @Sendable () async throws -> Value
) async throws -> Value? {
    try await withThrowingTaskGroup(of: Value?.self) { group in
        group.addTask { try await work() }
        group.addTask {
            try await clock.sleep(ms: ms)
            return nil
        }
        defer { group.cancelAll() }
        return try await group.next() ?? nil
    }
}
