import LiveCore
import Synchronization

/// 台本どおりに返す取得口。台本が尽きたら `rest` をくり返す。nil なら黙ったまま開いている。
package final class ScriptedChatSource: ChatSource {
    /// 1回の open がすること。
    package enum Step: Sendable {
        /// 全部渡してから `holdMs` 待って、正常に終わる。
        case pages([ChatPage], holdMs: Int64 = 0)
        /// `after` を渡してから失敗する。
        case fail(ChatSourceError, after: [ChatPage] = [])
        /// 約束に無い失敗をする。
        case crash
    }

    private struct Unexpected: Error {}

    private struct State {
        var script: [Step]
        var tokens: [String?] = []
        var openedAt: [Int64] = []
    }

    package let kind: ChatSourceKind
    private let time: VirtualTime
    private let rest: Step?
    private let state: Mutex<State>

    package init(_ kind: ChatSourceKind, time: VirtualTime, script: [Step], rest: Step? = nil) {
        self.kind = kind
        self.time = time
        self.rest = rest
        state = Mutex(State(script: script))
    }

    package var tokens: [String?] { state.withLock { $0.tokens } }
    package var openedAt: [Int64] { state.withLock { $0.openedAt } }

    package func open(liveChatId: String, pageToken: String?) -> AsyncThrowingStream<ChatPage, any Error> {
        let now = time.monotonicMs()
        let step = state.withLock { state -> Step? in
            state.tokens.append(pageToken)
            state.openedAt.append(now)
            return state.script.isEmpty ? rest : state.script.removeFirst()
        }
        return AsyncThrowingStream { output in
            switch step {
            case nil:
                break
            case .pages(let pages, let holdMs):
                for page in pages { output.yield(page) }
                let hold = Task(executorPreference: time) { [time] in
                    try? await time.sleep(ms: holdMs)
                    output.finish()
                }
                output.onTermination = { _ in hold.cancel() }
            case .fail(let error, let after):
                for page in after { output.yield(page) }
                output.finish(throwing: error)
            case .crash:
                output.finish(throwing: Unexpected())
            }
        }
    }
}

/// 残りを試験が決める割り当て。
package final class FakeQuotaLedger: QuotaLedger {
    private struct State {
        var left: Int
        var resetsAt: Int64
        var calls: [ApiMethod] = []
    }

    package let dailyLimit = 10_000
    private let time: VirtualTime
    private let state: Mutex<State>

    package init(time: VirtualTime, left: Int = 10_000, resetsInMs: Int64 = 20 * 3_600_000) {
        self.time = time
        state = Mutex(State(left: left, resetsAt: time.epochMs() + resetsInMs))
    }

    package var calls: [ApiMethod] { state.withLock { $0.calls } }

    package func record(_ method: ApiMethod) {
        state.withLock { state in
            roll(&state)
            state.calls.append(method)
            state.left = max(state.left - method.units, 0)
        }
    }

    package func remaining() -> Int {
        state.withLock { state in
            roll(&state)
            return state.left
        }
    }

    package func resetsAtEpochMs() -> Int64 {
        state.withLock { state in
            roll(&state)
            return state.resetsAt
        }
    }

    package func markExhausted() { state.withLock { $0.left = 0 } }

    private func roll(_ state: inout State) {
        while time.epochMs() >= state.resetsAt {
            state.left = dailyLimit
            state.resetsAt += 24 * 3_600_000
        }
    }
}
