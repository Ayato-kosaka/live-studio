import Foundation
import LiveCoreTesting
import Synchronization

@testable import LiveCore

/// 順に決めた応答を返す `HTTPTransport`。送られた要求を覚えておく。
final class FakeHTTP: HTTPTransport {
    enum Reply: Sendable {
        case json(Int, String, headers: [String: String] = [:])
        /// 応答が届かない（サーバーでは処理されたかもしれない）。
        case lost(HTTPFailure = .connection)
        /// 断片を順に渡す。`failure` があれば最後に投げる。
        case chunks([Data], failure: HTTPFailure? = nil)
    }

    private struct State {
        var replies: [Reply]
        var requests: [HTTPRequest] = []
    }

    private let state: Mutex<State>

    init(_ replies: [Reply]) {
        state = Mutex(State(replies: replies))
    }

    convenience init(_ bodies: String...) {
        self.init(bodies.map { .json(200, $0) })
    }

    var requests: [HTTPRequest] { state.withLock { $0.requests } }

    /// 例 `GET liveBroadcasts?id=b1&part=id`。
    var lines: [String] {
        requests.map { "\($0.method.rawValue) \($0.url.replacing(/^https?:\/\/[^\/]+\/(youtube\/v3\/)?/, with: ""))" }
    }

    func body(_ index: Int) -> JSONValue { requests[index].body.flatMap(JSONValue.parse) ?? .null }

    func open(_ request: HTTPRequest) async throws -> HTTPResponse {
        let reply = state.withLock { state -> Reply? in
            state.requests.append(request)
            return state.replies.isEmpty ? nil : state.replies.removeFirst()
        }
        switch reply {
        case nil:
            throw ContractError("用意していない要求: \(request)")
        case .lost(let failure):
            throw failure
        case .json(let status, let text, let headers):
            return HTTPResponse(status: status, headers: headers, body: AsyncThrowingStream { output in
                output.yield(Data(text.utf8))
                output.finish()
            })
        case .chunks(let chunks, let failure):
            return HTTPResponse(status: 200, headers: [:], body: AsyncThrowingStream { output in
                for chunk in chunks { output.yield(chunk) }
                output.finish(throwing: failure)
            })
        }
    }

    static func error(_ status: Int, _ reason: String) -> Reply {
        .json(status, #"{"error":{"code":\#(status),"message":"ここの文は使わない","errors":[{"reason":"\#(reason)"}]}}"#)
    }
}

/// いつも同じ認可を返す。
final class FakeAuth: AuthSession {
    private let calls = Mutex<(rejected: [Secret], issued: Int)>(([], 0))
    let state = StateSource(AuthState.signedIn).state

    var rejected: [Secret] { calls.withLock { $0.rejected } }

    func accessToken() async throws -> Secret {
        calls.withLock { calls in
            calls.issued += 1
            return Secret("token-\(calls.rejected.count)")
        }
    }

    func invalidate(_ token: Secret) { calls.withLock { $0.rejected.append(token) } }

    func signOut() async {}
}
