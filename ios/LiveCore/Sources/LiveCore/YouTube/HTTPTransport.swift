import Foundation

public enum HTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
}

public struct HTTPRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let method: HTTPMethod
    public let url: String
    public let headers: [String: String]
    /// `post`・`put` の本文。nil なら空の本文を送る。
    public let body: Data?
    public let contentType: String
    /// 応答の次の1片が届くまで待つ上限。
    public let readTimeoutMs: Int64
    /// 接続から読み終わりまでの上限。
    public let totalTimeoutMs: Int64

    public init(
        method: HTTPMethod,
        url: String,
        headers: [String: String] = [:],
        body: Data? = nil,
        contentType: String = "application/json; charset=utf-8",
        readTimeoutMs: Int64 = 15_000,
        totalTimeoutMs: Int64 = 30_000
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.contentType = contentType
        self.readTimeoutMs = readTimeoutMs
        self.totalTimeoutMs = totalTimeoutMs
    }

    /// 認可・本文・問い合わせの中身は出さない。
    public var description: String { "\(method.rawValue) \(url.prefix { $0 != "?" })" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public struct HTTPResponse: Sendable {
    public let status: Int
    private let headers: [String: String]

    /// 届いた分から順に流す。溜まるのを待たない。途中で切れたら `HTTPFailure` を投げる。1回だけ読める。
    public let body: AsyncThrowingStream<Data, any Error>

    public init(status: Int, headers: [String: String], body: AsyncThrowingStream<Data, any Error>) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
        self.body = body
    }

    /// 大文字と小文字は区別しない。
    public func header(_ name: String) -> String? { headers[name.lowercased()] }

    /// 応答を最後まで読む。`maxBytes` を超えたら、読むのをやめて `HTTPFailure.tooLarge`。
    public func data(maxBytes: Int = 16 * 1024 * 1024) async throws -> Data {
        var all = Data()
        for try await chunk in body {
            if all.count + chunk.count > maxBytes { throw HTTPFailure.tooLarge }
            all.append(chunk)
        }
        try Task.checkCancellation()
        return all
    }
}

/// 通信そのものの失敗。4xx・5xx は失敗ではなく、`HTTPResponse.status` で渡す。
public enum HTTPFailure: Error, Equatable, Sendable {
    /// 待つ上限を過ぎた。
    case timedOut
    /// 回線断・名前が引けない・証明書が正しくない など。
    case connection
    case tooLarge
}

/// HTTP の口。YouTube と Google への通信は、全部ここを通る。試験や、別の部品に替えるときに差し替える。
///
/// 実装が守ること:
/// - 失敗は `HTTPFailure`、取り消しは `CancellationError` で投げる
/// - 呼んだタスクが取り消されたら・`HTTPResponse.body` を読むのをやめたら、接続を速やかに閉じる
/// - 本文のある要求を、黙って送り直さない（配信枠やコメントが二重にできるため）
/// - リダイレクトを追わない（API は使わない。追うと、公衆 Wi-Fi のログイン画面を応答と取り違える）
/// - URL・見出し・本文をログに書かない
public protocol HTTPTransport: Sendable {
    /// 応答の頭が届いたら戻る。
    func open(_ request: HTTPRequest) async throws -> HTTPResponse
}
