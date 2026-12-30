import Synchronization

/// 待ちをまたいで1つずつ行うための鍵。頼んだ順に渡る。
///
/// 取り消されても、順番が来るまでは待つ。待っているあいだに取り消された仕事が、片づけをしないまま消えないようにするため。
/// `body` は、始めに自分で `Task.isCancelled` を見る。
final class AsyncLock: Sendable {
    private struct State {
        var held = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    func withLock<Result: Sendable>(
        isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> Result
    ) async rethrows -> Result {
        await acquire()
        defer { release() }
        return try await body()
    }

    private func acquire(isolation: isolated (any Actor)? = #isolation) async {
        await withCheckedContinuation { turn in
            let free = state.withLock { state in
                if state.held {
                    state.waiting.append(turn)
                    return false
                }
                state.held = true
                return true
            }
            if free { turn.resume() }
        }
    }

    private func release() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            if state.waiting.isEmpty {
                state.held = false
                return nil
            }
            return state.waiting.removeFirst()
        }
        next?.resume()
    }
}
