import LiveCore

/// 送り先。`live_session.destination` と設定のファイルで同じ字を使う。
public enum Destination: String, Codable, Sendable {
    case account = "ACCOUNT"
    case streamKey = "STREAM_KEY"
}

/// 途中で落ちた配信。次に開いたときに「続きから」を出す。
public struct OpenSession: Codable, Equatable, Sendable {
    public let sessionId: String
    public let startedAtEpochMs: Int64
    public let destination: Destination
    public let orientation: Orientation
    /// YouTube から消えた・期限が来たときは nil。
    public let broadcastId: String?
    public var title: String

    public init(
        sessionId: String, startedAtEpochMs: Int64, destination: Destination, orientation: Orientation,
        broadcastId: String? = nil, title: String = ""
    ) {
        self.sessionId = sessionId
        self.startedAtEpochMs = startedAtEpochMs
        self.destination = destination
        self.orientation = orientation
        self.broadcastId = broadcastId
        self.title = title
    }
}

/// 終わった配信のまとめ（F-14）。コメントと投稿者は入れない。
public struct Recap: Codable, Equatable, Sendable, Identifiable {
    public var summary: SessionSummary
    public var title: String
    public var watchUrl: String?
    /// 録画のファイル名。置き場はアプリを更新すると変わるので、名前だけを持つ。
    public var recordings: [String]
    /// 録画が途中で止まったとき true。
    public var recordingInterrupted: Bool
    /// 終えるときに閉じられなかった配信枠。
    public var leftOpenBroadcastId: String?

    /// 視聴者数・コメント・投げ銭の移り変わり（F-34）。取れなかった配信と、まだ読んでいないあいだは nil。
    public var insights: SessionInsights?

    /// YouTube から受け取ったものを、見せてよい期限。持っていなければ nil。
    public var youTubeExpiresAtMs: Int64?

    public var id: String { summary.header.sessionId }

    public init(
        summary: SessionSummary, title: String = "", watchUrl: String? = nil, recordings: [String] = [],
        recordingInterrupted: Bool = false, leftOpenBroadcastId: String? = nil, insights: SessionInsights? = nil,
        youTubeExpiresAtMs: Int64? = nil
    ) {
        self.summary = summary
        self.title = title
        self.watchUrl = watchUrl
        self.recordings = recordings
        self.recordingInterrupted = recordingInterrupted
        self.leftOpenBroadcastId = leftOpenBroadcastId
        self.insights = insights
        self.youTubeExpiresAtMs = youTubeExpiresAtMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            summary: try c.decode(SessionSummary.self, forKey: .summary),
            title: try c.decodeIfPresent(String.self, forKey: .title) ?? "",
            watchUrl: try c.decodeIfPresent(String.self, forKey: .watchUrl),
            recordings: try c.decodeIfPresent([String].self, forKey: .recordings) ?? [],
            recordingInterrupted: try c.decodeIfPresent(Bool.self, forKey: .recordingInterrupted) ?? false,
            leftOpenBroadcastId: try c.decodeIfPresent(String.self, forKey: .leftOpenBroadcastId),
            // 移り変わりだけが読めなくても、まとめは残す。
            insights: try? c.decodeIfPresent(SessionInsights.self, forKey: .insights)
        )
    }

    /// 期限を過ぎていれば、YouTube から受け取ったものを除いた形。消すのが間に合わなくても、見せないため。
    public func shown(atEpochMs now: Int64) -> Recap {
        youTubeExpiresAtMs.map { $0 <= now } ?? false ? withoutYouTube : self
    }

    public var withoutYouTube: Recap {
        var next = self
        next.title = ""
        next.watchUrl = nil
        next.leftOpenBroadcastId = nil
        next.insights = nil
        next.summary.peakViewers = nil
        next.summary.chatReceived = 0
        next.youTubeExpiresAtMs = nil
        return next
    }
}

/// YouTube の配信枠（`youtube_broadcast`）。
public struct BroadcastRecord: Equatable, Sendable {
    public enum Access: String, Sendable {
        /// ログインして読んだ。ログアウトで消える。
        case account = "ACCOUNT"
        /// ログインなしで、公開の配信を読んだ。
        case apiKey = "API_KEY"
    }

    public let id: String
    public let access: Access
    public var title: String
    var privacy: Privacy?
    var scheduledStartMs: Int64?
    var actualStartMs: Int64?

    public init(_ broadcast: Broadcast) {
        id = broadcast.id
        access = .account
        title = broadcast.title
        privacy = broadcast.privacy
        scheduledStartMs = broadcast.scheduledStartMs
        actualStartMs = broadcast.actualStartMs
    }

    public init(_ live: PublicLive) {
        id = live.videoId
        access = .apiKey
        title = live.title
    }

    init(id: String, access: Access, title: String) {
        self.id = id
        self.access = access
        self.title = title
    }

    static func watchUrl(_ id: String) -> String { "https://www.youtube.com/watch?v=\(id)" }
}

/// 始めた配信。
public struct SessionStart: Equatable, Sendable {
    public let header: SessionHeader
    public let destination: Destination
    /// 利用者がこのアプリで入れた題だけ。YouTube から読んだ題は入れない（28日で消えなくなる）。
    public var titleInput: String?
    public let orientation: Orientation
    public let target: QualityTarget

    public init(header: SessionHeader, destination: Destination, titleInput: String?, orientation: Orientation, target: QualityTarget) {
        self.header = header
        self.destination = destination
        self.titleInput = titleInput
        self.orientation = orientation
        self.target = target
    }
}

public struct RecordingRecord: Equatable, Sendable {
    public let name: String
    public let bytes: Int64

    public init(name: String, bytes: Int64) {
        self.name = name
        self.bytes = bytes
    }
}

/// 終わった配信の、始めたときには分からなかったこと。
public struct SessionEnd: Sendable {
    /// 途中で落ちたときは nil。
    public let endedAtMs: Int64?
    /// 計測の記録が残っていなければ nil。長さは、最後に動いていた時刻から出す。
    public let summary: SessionSummary?
    public let recordings: [RecordingRecord]
    public let recordingInterrupted: Bool
    /// YouTube の側で終えられなかった。
    public let leftOpen: Bool

    public init(endedAtMs: Int64?, summary: SessionSummary?, recordings: [RecordingRecord], recordingInterrupted: Bool, leftOpen: Bool) {
        self.endedAtMs = endedAtMs
        self.summary = summary
        self.recordings = recordings
        self.recordingInterrupted = recordingInterrupted
        self.leftOpen = leftOpen
    }
}
