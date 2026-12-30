import Foundation

/// YouTube Data API による `ChatSource`。
///
/// `credential` が `.key` なら、ログインなしで公開の配信のコメントを読む。
/// 出所: https://developers.google.com/youtube/v3/live/docs/liveChatMessages/streamList （2026-12-30 確認）
public struct YouTubeChatSource: ChatSource {
    /// API の上限。1回5単位は件数によらないので、いつも最大で頼む。
    static let pageSize = 2_000

    private static let streamSilenceMs: Int64 = 15_000

    /// サーバー側の期限は30秒。
    private static let streamTotalMs: Int64 = 40_000
    private static let pollSilenceMs: Int64 = 10_000
    private static let pollTotalMs: Int64 = 20_000
    private static let errorPrefixBytes = 32

    public let kind: ChatSourceKind
    private let transport: any HTTPTransport
    private let credential: ApiCredential
    private let clock: any LiveClock
    private let origin: String
    private let language: String

    /// `language` は、金額・お知らせ・スタンプの説明の言葉。
    public init(
        kind: ChatSourceKind,
        transport: any HTTPTransport,
        credential: ApiCredential,
        clock: any LiveClock,
        origin: String = YouTubeOrigin.api,
        language: String = "ja"
    ) {
        self.kind = kind
        self.transport = transport
        self.credential = credential
        self.clock = clock
        self.origin = origin
        self.language = language
    }

    public func open(liveChatId: String, pageToken: String?) -> AsyncThrowingStream<ChatPage, any Error> {
        AsyncThrowingStream { output in
            let task = Task {
                do {
                    try await read(liveChatId, pageToken) { output.yield($0) }
                    output.finish()
                } catch {
                    output.finish(throwing: Self.translate(error))
                }
            }
            output.onTermination = { _ in task.cancel() }
        }
    }

    private static func translate(_ error: any Error) -> any Error {
        switch error {
        case let error as LiveApiError: ChatSourceError(error.kind == .transient ? .transient : .unauthorized, reason: error.reason)
        case is HTTPFailure: ChatSourceError(.transient, reason: "network")
        default: error
        }
    }

    private func read(_ liveChatId: String, _ pageToken: String?, _ emit: (ChatPage) -> Void) async throws {
        let isStream = kind == .stream
        let url = apiURL(origin: origin, path: isStream ? "liveChat/messages/stream" : "liveChat/messages", query: [
            ("part", "id,snippet,authorDetails"),
            ("liveChatId", liveChatId),
            ("hl", language),
            ("maxResults", String(Self.pageSize)),
            ("pageToken", pageToken),
        ])
        let authorization = try await credential.authorize()
        var headers = authorization.headers
        // 圧縮すると、途中の機器や圧縮器が溜めてから出すことがあり、低遅延の意味がなくなる。
        if isStream { headers["Accept-Encoding"] = "identity" }
        let response = try await transport.open(HTTPRequest(
            method: .get,
            url: url,
            headers: headers,
            readTimeoutMs: isStream ? Self.streamSilenceMs : Self.pollSilenceMs,
            totalTimeoutMs: isStream ? Self.streamTotalMs : Self.pollTotalMs
        ))
        guard (200...299).contains(response.status) else {
            let failure = ApiFailure.parse(
                status: response.status, body: try await response.data(), retryAfter: response.header("Retry-After")
            )
            if failure.kind == .unauthorized { authorization.rejected() }
            throw chatError(failure)
        }
        if isStream { try await readStream(response, emit) } else { emit(try decode(await response.data())) }
    }

    private func readStream(_ response: HTTPResponse, _ emit: (ChatPage) -> Void) async throws {
        var splitter = JSONObjectSplitter()
        do {
            for try await chunk in response.body {
                let objects: [Data]
                do {
                    objects = try splitter.feed(chunk)
                } catch {
                    throw ChatSourceError(.unsupported, reason: "malformedStream")
                }
                for object in objects { emit(try decode(object)) }
            }
        } catch HTTPFailure.timedOut where !splitter.isMidObject {
            // 静かなまま、サーバーが閉じる約10秒を過ぎた。コメントが無いだけか回線が死んだかはここでは分からないので、
            // 閉じられたのと同じに扱う。回線が死んでいれば、次に開くときに失敗する。
            return
        }
        try Task.checkCancellation()
        // 応答が途中で終わった。
        if splitter.isMidObject { throw HTTPFailure.connection }
    }

    private func decode(_ data: Data) throws -> ChatPage {
        // 200 で始まった後の失敗は、応答の並びの中に {"error":…} として届く。
        if data.prefix(Self.errorPrefixBytes).range(of: Data(#""error""#.utf8)) != nil {
            let failure = ApiFailure(JSONValue.parse(data) ?? .null, status: 0)
            if failure.status != 0 || failure.reason != nil { throw chatError(failure) }
        }
        guard let page = try? ChatApiCodec.decodePage(data, nowMs: clock.epochMs()) else {
            throw ChatSourceError(.transient, reason: "malformedResponse")
        }
        return page
    }

    private func chatError(_ failure: ApiFailure) -> ChatSourceError {
        let error: ChatSourceError.Kind = switch failure.reason {
        case "liveChatEnded": .chatEnded
        case "pageTokenInvalid", "invalidPageToken": .pageTokenInvalid
        case "liveChatDisabled", "liveChatNotFound": .forbidden
        default:
            switch failure.kind {
            case .transient: .transient
            case .unauthorized: .unauthorized
            case .rateLimited: .rateLimited
            case .quotaExceeded: .quotaExceeded
            case .forbidden, .liveNotEnabled, .invalidTransition: .forbidden
            // 理由の無い 404・405・501 は、コメントではなく口そのものが無い。
            case .notFound, .invalidRequest: kind == .stream ? .unsupported : .forbidden
            }
        }
        return ChatSourceError(error, retryAfterMs: failure.retryAfterMs, reason: failure.reason)
    }
}
