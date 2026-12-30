import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization

/// `URLSession` による `HTTPTransport`。アプリで1つだけ作って使い回す（接続を使い回せる）。
public final class URLSessionTransport: HTTPTransport {
    private let session: URLSession
    private let delegate: Delegate
    private let clock: any LiveClock

    public init(clock: any LiveClock = SystemLiveClock()) {
        let configuration = URLSessionConfiguration.ephemeral
        // 認可つきの応答を端末に残さない。
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        delegate = Delegate()
        self.clock = clock
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func open(_ request: HTTPRequest) async throws -> HTTPResponse {
        try Task.checkCancellation()
        guard let url = URL(string: request.url) else { throw HTTPFailure.connection }
        var native = URLRequest(url: url)
        native.httpMethod = request.method.rawValue
        // 時間切れは下の見張りで決める。こちらは、それより先に切れないようにするだけ。
        native.timeoutInterval = Double(request.totalTimeoutMs) / 1_000 + 30
        for (name, value) in request.headers { native.setValue(value, forHTTPHeaderField: name) }
        if request.method == .post || request.method == .put {
            native.httpBody = request.body ?? Data()
            native.setValue(request.contentType, forHTTPHeaderField: "Content-Type")
        }

        let task = session.dataTask(with: native)
        let exchange = Exchange(task: task, nowMs: clock.monotonicMs(), clock: clock)
        delegate.register(exchange, for: task.taskIdentifier)
        exchange.watch(readTimeoutMs: request.readTimeoutMs, totalTimeoutMs: request.totalTimeoutMs)
        return try await withTaskCancellationHandler {
            try await exchange.head()
        } onCancel: {
            exchange.finish(CancellationError())
        }
    }

    /// 要求1つぶんの受け渡し。
    private final class Exchange: Sendable {
        private struct State {
            var waiting: CheckedContinuation<HTTPResponse, any Error>?
            /// `head()` より先に届いた結果。
            var early: Result<HTTPResponse, any Error>?
            var answered = false
            var finished = false
            var lastHeardMs: Int64
            var watchdog: Task<Void, Never>?
            /// 応答に渡したら手放す。ここが持ち続けると、読む側がやめたことに気付けない。
            var body: AsyncThrowingStream<Data, any Error>?
        }

        private let task: URLSessionDataTask
        private let clock: any LiveClock
        private let startedMs: Int64
        private let state: Mutex<State>
        private let output: AsyncThrowingStream<Data, any Error>.Continuation

        init(task: URLSessionDataTask, nowMs: Int64, clock: any LiveClock) {
            self.task = task
            self.clock = clock
            startedMs = nowMs
            let body: AsyncThrowingStream<Data, any Error>
            (body, output) = AsyncThrowingStream.makeStream(of: Data.self, throwing: (any Error).self)
            state = Mutex(State(lastHeardMs: nowMs, body: body))
            output.onTermination = { [weak self] reason in
                if case .cancelled = reason { self?.finish(CancellationError()) }
            }
        }

        func head() async throws -> HTTPResponse {
            try await withCheckedThrowingContinuation { continuation in
                let ready = state.withLock { state -> Result<HTTPResponse, any Error>? in
                    if let early = state.early {
                        state.early = nil
                        return early
                    }
                    state.waiting = continuation
                    return nil
                }
                if let ready { continuation.resume(with: ready) } else { task.resume() }
            }
        }

        /// 静かすぎる・長すぎる接続を切る。`URLSession` の上限は OS により数え方が違うので、自分で見張る。
        func watch(readTimeoutMs: Int64, totalTimeoutMs: Int64) {
            let watchdog = Task { [weak self, clock, startedMs] in
                while !Task.isCancelled {
                    guard let heard = self?.state.withLock({ $0.lastHeardMs }) else { return }
                    let left = min(heard + readTimeoutMs, startedMs + totalTimeoutMs) - clock.monotonicMs()
                    if left <= 0 {
                        self?.finish(HTTPFailure.timedOut)
                        return
                    }
                    try? await clock.sleep(ms: left)
                }
            }
            let isOver = state.withLock { state in
                state.watchdog = watchdog
                return state.finished
            }
            if isOver { watchdog.cancel() }
        }

        func received(_ response: URLResponse) {
            guard let response = response as? HTTPURLResponse else { return finish(HTTPFailure.connection) }
            var headers: [String: String] = [:]
            for (name, value) in response.allHeaderFields {
                if let name = name as? String, let value = value as? String { headers[name] = value }
            }
            heard()
            let body = state.withLock { state in
                defer { state.body = nil }
                return state.body
            }
            guard let body else { return }
            answer(.success(HTTPResponse(status: response.statusCode, headers: headers, body: body)))
        }

        func received(_ data: Data) {
            heard()
            output.yield(data)
        }

        /// `failure` が nil なら、最後まで届いた。2度目からは何もしない。
        func finish(_ failure: (any Error)?) {
            let watchdog = state.withLock { state -> Task<Void, Never>?? in
                if state.finished { return nil }
                state.finished = true
                return .some(state.watchdog)
            }
            guard let watchdog else { return }
            watchdog?.cancel()
            if let failure {
                task.cancel()
                answer(.failure(failure))
                output.finish(throwing: failure)
            } else {
                // 頭が届かないまま正常に終わることは無いが、待ち続けないようにする。
                answer(.failure(HTTPFailure.connection))
                output.finish()
            }
        }

        private func heard() {
            let now = clock.monotonicMs()
            state.withLock { $0.lastHeardMs = now }
        }

        private func answer(_ result: Result<HTTPResponse, any Error>) {
            let waiting = state.withLock { state -> CheckedContinuation<HTTPResponse, any Error>? in
                if state.answered { return nil }
                state.answered = true
                if state.waiting == nil { state.early = result }
                defer { state.waiting = nil }
                return state.waiting
            }
            waiting?.resume(with: result)
        }
    }

    private final class Delegate: NSObject, URLSessionDataDelegate {
        private let exchanges = Mutex<[Int: Exchange]>([:])

        func register(_ exchange: Exchange, for id: Int) {
            exchanges.withLock { $0[id] = exchange }
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            exchange(dataTask)?.received(response)
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            exchange(dataTask)?.received(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let exchange = exchanges.withLock { $0.removeValue(forKey: task.taskIdentifier) }
            // 元の失敗の文には URL が入るので、引き継がない。
            exchange?.finish(error.map { ($0 as? URLError)?.code == .timedOut ? HTTPFailure.timedOut : .connection })
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }

        private func exchange(_ task: URLSessionTask) -> Exchange? {
            exchanges.withLock { $0[task.taskIdentifier] }
        }
    }
}
