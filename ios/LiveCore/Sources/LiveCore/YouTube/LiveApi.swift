public enum Privacy: String, Codable, Sendable, CaseIterable {
    case `public` = "PUBLIC"
    case unlisted = "UNLISTED"
    case `private` = "PRIVATE"
}

/// YouTube の `lifeCycleStatus`。
public enum BroadcastStatus: String, Sendable, CaseIterable {
    case created = "CREATED"
    case ready = "READY"
    case testStarting = "TEST_STARTING"
    case testing = "TESTING"
    case liveStarting = "LIVE_STARTING"
    case live = "LIVE"
    case complete = "COMPLETE"
    case revoked = "REVOKED"
}

public struct MyChannel: Equatable, Sendable {
    public let id: String
    public let title: String
    public let avatarUrl: String?

    public init(id: String, title: String, avatarUrl: String? = nil) {
        self.id = id
        self.title = title
        self.avatarUrl = avatarUrl
    }
}

/// 配信枠。
public struct Broadcast: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let privacy: Privacy
    public let status: BroadcastStatus
    /// 結ばれている映像の入口。まだ無ければ nil。
    public let boundStreamId: String?
    public let liveChatId: String?
    public let scheduledStartMs: Int64?
    public let actualStartMs: Int64?
    /// true だと、映像が途切れたときに YouTube が配信を終える。続きから配信（F-03）では必ず false にする。
    public let autoStop: Bool

    public init(
        id: String,
        title: String,
        privacy: Privacy,
        status: BroadcastStatus,
        boundStreamId: String? = nil,
        liveChatId: String? = nil,
        scheduledStartMs: Int64? = nil,
        actualStartMs: Int64? = nil,
        autoStop: Bool = false
    ) {
        self.id = id
        self.title = title
        self.privacy = privacy
        self.status = status
        self.boundStreamId = boundStreamId
        self.liveChatId = liveChatId
        self.scheduledStartMs = scheduledStartMs
        self.actualStartMs = actualStartMs
        self.autoStop = autoStop
    }

    public var watchUrl: String { "https://www.youtube.com/watch?v=\(id)" }
}

public struct NewBroadcast: Equatable, Sendable {
    public let title: String
    public let privacy: Privacy
    public let madeForKids: Bool
    public let description: String
    /// nil なら今すぐ。
    public let scheduledStartMs: Int64?

    /// 題は利用者が打つので、決まりに合わないときは `ContractError` を投げる（画面でそのまま知らせる）。
    public init(
        title: String,
        privacy: Privacy,
        madeForKids: Bool,
        description: String = "",
        scheduledStartMs: Int64? = nil
    ) throws {
        try Self.validate(title: title)
        self.title = title
        self.privacy = privacy
        self.madeForKids = madeForKids
        self.description = description
        self.scheduledStartMs = scheduledStartMs
    }

    /// 数え方は Android とそろえて UTF-16 の長さ（絵文字は2以上）。
    static func validate(title: String) throws {
        try require(!title.allSatisfy(\.isWhitespace) && title.utf16.count <= 100, "題は1〜100字")
    }
}

public enum IngestStatus: String, Sendable {
    case ready = "READY"
    case active = "ACTIVE"
    case inactive = "INACTIVE"
}

public enum IngestHealth: String, Sendable {
    case good = "GOOD"
    case ok = "OK"
    case bad = "BAD"
    case noData = "NO_DATA"
}

/// 映像の入口。`streamKey` は秘密。
public struct IngestStream: Equatable, Sendable, Identifiable {
    public let id: String
    /// 例 `rtmps://a.rtmps.youtube.com:443/live2`。
    public let rtmpsUrl: String
    public let backupRtmpsUrl: String?
    public let streamKey: Secret
    public let status: IngestStatus
    public let health: IngestHealth
    /// 健康度の指摘（YouTube の `configurationIssues[].type`）。
    public let issues: [String]

    public init(
        id: String,
        rtmpsUrl: String,
        backupRtmpsUrl: String? = nil,
        streamKey: Secret,
        status: IngestStatus,
        health: IngestHealth = .noData,
        issues: [String] = []
    ) {
        self.id = id
        self.rtmpsUrl = rtmpsUrl
        self.backupRtmpsUrl = backupRtmpsUrl
        self.streamKey = streamKey
        self.status = status
        self.health = health
        self.issues = issues
    }
}

/// `reason` は YouTube が返した理由の名前（例 `invalidTransition`）。認可や鍵を入れない。
public struct LiveApiError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable, CaseIterable {
        /// 回線断・時間切れ・5xx。読むだけの要求は開き直してよい。書く要求は、先に状態を読んで二重にならないか確かめる。
        case transient = "TRANSIENT"
        case unauthorized = "UNAUTHORIZED"

        /// チャンネルでライブ配信が有効になっていない。
        case liveNotEnabled = "LIVE_NOT_ENABLED"
        case forbidden = "FORBIDDEN"
        case notFound = "NOT_FOUND"
        case invalidRequest = "INVALID_REQUEST"

        /// 今の状態からは移せない（映像がまだ届いていない、既に終わっている など）。
        case invalidTransition = "INVALID_TRANSITION"
        case rateLimited = "RATE_LIMITED"
        case quotaExceeded = "QUOTA_EXCEEDED"
    }

    public let kind: Kind
    public let reason: String?

    public init(_ kind: Kind, reason: String? = nil) {
        self.kind = kind
        self.reason = reason
    }

    public var description: String { [kind.rawValue, reason].compactMap(\.self).joined(separator: ": ") }
}

/// 配信枠・映像の入口・チャットの操作（F-02・F-03・F-10）。コメントを読む口はここに置かない（`ChatHub` だけが読む）。
///
/// 実装が守ること:
/// - 要求のたびに `QuotaLedger.record` を呼ぶ
/// - 401 は認可を取り直して1回だけやり直す
/// - 失敗は `LiveApiError` だけで投げる（取り消しは `CancellationError`）。認可・配信キーを文にもログにも入れない
/// - 接続先は組み立てるときに渡す（試験では擬似 YouTube につなぐ）
public protocol LiveApi: Sendable {
    func myChannel() async throws -> MyChannel

    /// 進行中の配信枠。続きから配信（F-03）の候補。
    func activeBroadcasts() async throws -> [Broadcast]

    func upcomingBroadcasts() async throws -> [Broadcast]

    func broadcast(id: String) async throws -> Broadcast

    /// 枠を作る。自動開始は入り（映像が届いたら始まる）、自動終了は切り（途切れても終わらない）で作る。
    func createBroadcast(_ request: NewBroadcast) async throws -> Broadcast

    /// 題・公開範囲を変える。配信中でもよい。nil の欄は変えない（YouTube は書かなかった欄を消すので、実装が今の値を読んで埋める）。
    func updateBroadcast(id: String, title: String?, privacy: Privacy?) async throws -> Broadcast

    /// 自動終了を切る（F-03）。Studio などで作った枠を続ける前に呼ぶ。もう切れていれば何もせず今の枠を返す。配信中でもよい。
    func disableAutoStop(id: String) async throws -> Broadcast

    /// このアプリ用の入口を返す。無ければ作り、次からは同じものを使い回す（別の端末でも同じ鍵で続けられるように）。
    func reusableStream() async throws -> IngestStream

    func stream(id: String) async throws -> IngestStream

    func bind(broadcastId: String, streamId: String) async throws -> Broadcast

    /// 配信を始める。入口が `active` になってから呼ぶ。既に `live` なら何もせず今の枠を返す。
    func goLive(broadcastId: String) async throws -> Broadcast

    /// 配信を終える。既に `complete` なら何もせず今の枠を返す。**利用者が「終了」を選んだときだけ**呼ぶ。
    func complete(broadcastId: String) async throws -> Broadcast

    /// 同時視聴者数。非公開の設定などで分からなければ nil。
    func concurrentViewers(broadcastId: String) async throws -> Int64?

    func sendChat(liveChatId: String, text: String) async throws

    func deleteChat(messageId: String) async throws

    /// 追放。`durationSec` が nil なら恒久、あれば一時停止（最長 86,400 秒）。返り値は `unban` に渡す ID。
    func ban(liveChatId: String, channelId: String, durationSec: Int64?) async throws -> String

    func unban(banId: String) async throws
}
