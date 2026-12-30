/// API の応答1つぶん。
public struct ChatPage: Equatable, Sendable {
    /// 古い順。
    public let events: [ChatEvent]
    /// 次に開くときに渡す続きの位置。nil なら続きが無く、先頭から開き直す（そのとき直近75件ほどが再び届く）。
    public let nextPageToken: String?
    /// `list` だけが返す、次に読むまでの最短の間隔。これより速く読むと拒まれる。`streamList` では nil。
    public let pollingIntervalMs: Int64?
    /// 配信が終わっていれば、その時刻（壁時計のミリ秒）。
    public let offlineAtMs: Int64?

    public init(
        events: [ChatEvent],
        nextPageToken: String?,
        pollingIntervalMs: Int64? = nil,
        offlineAtMs: Int64? = nil
    ) {
        self.events = events
        self.nextPageToken = nextPageToken
        self.pollingIntervalMs = pollingIntervalMs
        self.offlineAtMs = offlineAtMs
    }
}

public enum ChatSourceKind: String, Codable, Sendable {
    case stream = "STREAM"
    case poll = "POLL"
}

/// コメントの取得口。YouTube への要求1回ぶんだけを受け持ち、くり返し・重複の除去・割り当ての計算はしない（それは `ChatHub`）。
///
/// 実装は2つ: `liveChatMessages.streamList`（`stream`）と `liveChatMessages.list`（`poll`）。
public protocol ChatSource: Sendable {
    var kind: ChatSourceKind { get }

    /// 1回だけ開く。**1回の呼び出しが API の要求1回**で、割り当て5単位にあたる。
    ///
    /// - `stream`: 応答が届くたびに `ChatPage` を流し、サーバーが閉じたら（約10秒）正常に終わる。閉じたのは失敗ではない
    /// - `poll`: `ChatPage` を1つ流して終わる
    /// - 失敗は `ChatSourceError` で投げる。読むのをやめたら（取り消し・破棄）、接続を速やかに閉じる
    ///
    /// `pageToken` は直前の `ChatPage.nextPageToken`。最初と、`pageTokenInvalid` の後は nil。
    func open(liveChatId: String, pageToken: String?) -> AsyncThrowingStream<ChatPage, any Error>
}

public struct ChatSourceError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable, CaseIterable {
        /// 回線断・時間切れ・サーバー側の一時的な失敗。間を空けて開き直す。
        case transient = "TRANSIENT"

        /// 読む間隔が速すぎる。間隔を延ばして続ける。
        case rateLimited = "RATE_LIMITED"

        /// 1日の割り当てを使い切った。日付が変わるまで止めて知らせる。
        case quotaExceeded = "QUOTA_EXCEEDED"

        /// 認可が無い・切れた。`AuthSession` で取り直して1回だけ開き直す。
        case unauthorized = "UNAUTHORIZED"

        /// 読む権限が無い、またはチャットが無効。開き直しても変わらない。
        case forbidden = "FORBIDDEN"

        /// 続きの位置が無効。先頭から開き直す。
        case pageTokenInvalid = "PAGE_TOKEN_INVALID"

        /// チャットが終わった（YouTube は終了を出来事ではなく 403 `liveChatEnded` で知らせる）。
        case chatEnded = "CHAT_ENDED"

        /// この取得口が使えない（例: 接続の方式が通らない回線）。もう一方の取得口に切り替える。
        case unsupported = "UNSUPPORTED"
    }

    public let kind: Kind
    /// サーバーが待ち時間を指定したとき（`Retry-After`）。
    public let retryAfterMs: Int64?
    /// 原因の名前だけ。認可・コメントの本文を入れない。
    public let reason: String?

    public init(_ kind: Kind, retryAfterMs: Int64? = nil, reason: String? = nil) {
        self.kind = kind
        self.retryAfterMs = retryAfterMs
        self.reason = reason
    }

    public var description: String { [kind.rawValue, reason].compactMap(\.self).joined(separator: ": ") }
}
