/// YouTube Data API v3 による `LiveApi`。
/// 欄と条件の出所: https://developers.google.com/youtube/v3/live/docs （2026-12-30 確認）
public final class YouTubeLiveApi: LiveApi {
    private static let streamParts = "id,snippet,cdn,status,contentDetails"
    private static let startMarginMs: Int64 = 30_000
    private static let testingPollMs: Int64 = 2_000
    private static let testingLimitMs: Int64 = 60_000
    private static let started: Set<BroadcastStatus> = [.live, .liveStarting]

    private let http: YouTubeHTTP
    private let clock: any LiveClock
    private let streamTitle: String

    /// `streamTitle` はこのアプリの入口に付ける名前。YouTube Studio で利用者にも見える。これで見分けて使い回すので、
    /// **両 OS で同じ文字にし、一度公開したら変えない**（変えると新しい鍵ができ、別の端末から続けられなくなる）。
    public init(
        transport: any HTTPTransport,
        session: any AuthSession,
        quota: any QuotaLedger,
        clock: any LiveClock,
        origin: String = YouTubeOrigin.api,
        streamTitle: String = "スマートフォン配信"
    ) {
        http = YouTubeHTTP(transport: transport, credential: .user(session), quota: quota, origin: origin, clock: clock)
        self.clock = clock
        self.streamTitle = streamTitle
    }

    public func myChannel() async throws -> MyChannel {
        let reply = try await http.get(.channelsList, "channels", [("part", "id,snippet"), ("mine", "true")])
        guard let item = reply.items.first else { throw LiveApiError(.notFound, reason: "channelNotFound") }
        guard let id = item["id"].text else { throw YouTubeHTTP.malformed }
        return MyChannel(
            id: id,
            title: item["snippet"]["title"].text ?? "",
            avatarUrl: item["snippet"]["thumbnails"]["default"]["url"].text
        )
    }

    public func activeBroadcasts() async throws -> [Broadcast] { try await broadcasts("active") }

    public func upcomingBroadcasts() async throws -> [Broadcast] { try await broadcasts("upcoming") }

    private func broadcasts(_ status: String) async throws -> [Broadcast] {
        try await http.pages(.broadcastsList, "liveBroadcasts", [("part", YouTubeHTTP.broadcastParts), ("broadcastStatus", status)])
            .map { try Broadcast($0) }
    }

    public func broadcast(id: String) async throws -> Broadcast { try Broadcast(await http.broadcast(id)) }

    public func createBroadcast(_ request: NewBroadcast) async throws -> Broadcast {
        // 予定時刻は未来でないと断られる。端末の時計の少しの遅れも見込む。映像が届けば、この時刻を待たずに始まる。
        let scheduled = Timestamp.format(request.scheduledStartMs ?? (clock.epochMs() + Self.startMarginMs))
        let body: JSONValue = [
            "snippet": [
                "title": .string(request.title),
                "description": .string(request.description),
                "scheduledStartTime": .string(scheduled),
            ],
            "status": [
                "privacyStatus": .string(request.privacy.apiName),
                "selfDeclaredMadeForKids": .bool(request.madeForKids),
            ],
            "contentDetails": [
                "enableAutoStart": true,
                "enableAutoStop": false,
                // 既定の true のままだと、先に「テスト中」へ移さないと始められない。
                "monitorStream": ["enableMonitorStream": false],
            ],
        ]
        do {
            let made = try await http.write(.broadcastsInsert, .post, "liveBroadcasts", [("part", YouTubeHTTP.broadcastParts)], body: body)
            return try Broadcast(made)
        } catch let error as LiveApiError where error.kind == .transient {
            // 応答だけが失われて、枠はできていることがある。題と予定時刻が同じ枠があれば、それを使う。
            let made = try await ignoringApiErrors { try await self.upcomingBroadcasts() } ?? []
            guard let found = made.first(where: {
                $0.title == request.title && $0.scheduledStartMs == Timestamp.parse(scheduled)
            }) else { throw error }
            return found
        }
    }

    public func updateBroadcast(id: String, title: String?, privacy: Privacy?) async throws -> Broadcast {
        if let title { try NewBroadcast.validate(title: title) }
        let current = try await http.broadcast(id)
        if title == nil && privacy == nil { return try Broadcast(current) }
        var changes: [String: JSONValue] = [:]
        if let title {
            changes["snippet"] = current.snippet(with: ["title": .string(title)])
        }
        if let privacy { changes["status"] = ["privacyStatus": .string(privacy.apiName)] }
        return try Broadcast(await http.updateBroadcast(current, changes))
    }

    public func disableAutoStop(id: String) async throws -> Broadcast {
        let current = try await http.broadcast(id)
        guard current["contentDetails"]["enableAutoStop"].isTrue else { return try Broadcast(current) }
        return try Broadcast(await http.updateBroadcast(current, ["contentDetails": current.details(with: ["enableAutoStop": false])]))
    }

    public func reusableStream() async throws -> IngestStream {
        if let found = try await findStream() { return found }
        let body: JSONValue = [
            "snippet": ["title": .string(streamTitle)],
            "cdn": [
                "ingestionType": "rtmp",
                // 熱と回線に合わせて途中で画質を変えるので、固定しない。作った後は変えられない。
                "resolution": "variable",
                "frameRate": "variable",
            ],
            "contentDetails": ["isReusable": true],
        ]
        do {
            return try IngestStream(await http.write(.streamsInsert, .post, "liveStreams", [("part", Self.streamParts)], body: body))
        } catch let error as LiveApiError where error.kind == .transient {
            guard let made = try await ignoringApiErrors({ try await self.findStream() }) ?? nil else { throw error }
            return made
        }
    }

    /// 同じ名前が2つあっても、どの端末でも同じものを選ぶように、いちばん古いものにする。
    private func findStream() async throws -> IngestStream? {
        try await http.pages(.streamsList, "liveStreams", [("part", Self.streamParts), ("mine", "true")])
            .filter {
                $0["snippet"]["title"].text == streamTitle
                    && $0["cdn"]["ingestionType"].text == "rtmp" && $0["cdn"]["resolution"].text == "variable"
            }
            .min {
                ($0["snippet"]["publishedAt"].time ?? .max, $0["id"].text ?? "")
                    < ($1["snippet"]["publishedAt"].time ?? .max, $1["id"].text ?? "")
            }
            .map { try IngestStream($0) }
    }

    public func stream(id: String) async throws -> IngestStream {
        let reply = try await http.get(.streamsList, "liveStreams", [("part", Self.streamParts), ("id", id)])
        guard let item = reply.items.first else { throw LiveApiError(.notFound, reason: "liveStreamNotFound") }
        return try IngestStream(item)
    }

    public func bind(broadcastId: String, streamId: String) async throws -> Broadcast {
        try Broadcast(await http.write(
            .broadcastsBind, .post, "liveBroadcasts/bind",
            [("id", broadcastId), ("streamId", streamId), ("part", YouTubeHTTP.broadcastParts)]
        ))
    }

    public func goLive(broadcastId: String) async throws -> Broadcast {
        let raw = try await http.broadcast(broadcastId)
        let now = try Broadcast(raw)
        if Self.started.contains(now.status) { return now }
        // Studio で作った枠は、先に「テスト中」を通らないと始められないことがある。
        let needsTesting = raw["contentDetails"]["monitorStream"]["enableMonitorStream"].isTrue
        if needsTesting, [.created, .ready, .testStarting].contains(now.status) {
            if now.status != .testStarting {
                let moved = try await transition(broadcastId, to: "testing", done: Self.started.union([.testing, .testStarting]))
                if Self.started.contains(moved.status) { return moved }
            }
            try await awaitTesting(broadcastId)
        }
        return try await transition(broadcastId, to: "live", done: Self.started)
    }

    /// 「テスト中」になるまでは、公式の案内で通常5〜10秒、長くて1分。
    private func awaitTesting(_ broadcastId: String) async throws {
        let deadline = clock.monotonicMs() + Self.testingLimitMs
        while try await broadcast(id: broadcastId).status == .testStarting {
            if clock.monotonicMs() >= deadline { throw LiveApiError(.transient, reason: "testStarting") }
            try await clock.sleep(ms: Self.testingPollMs)
        }
    }

    public func complete(broadcastId: String) async throws -> Broadcast {
        let now = try await broadcast(id: broadcastId)
        if now.status == .complete { return now }
        return try await transition(broadcastId, to: "complete", done: [.complete])
    }

    /// 状態を移す。失敗しても、読み直して `done` になっていれば成功とする。
    /// 応答だけが失われたときと、自動開始と重なって「もう移っている」と断られたときに、失敗と見せないため。
    private func transition(_ id: String, to status: String, done: Set<BroadcastStatus>) async throws -> Broadcast {
        do {
            return try Broadcast(await http.write(
                .broadcastsTransition, .post, "liveBroadcasts/transition",
                [("id", id), ("broadcastStatus", status), ("part", YouTubeHTTP.broadcastParts)]
            ))
        } catch let error as LiveApiError where error.kind == .transient || error.kind == .invalidTransition {
            guard let now = try await ignoringApiErrors({ try await self.broadcast(id: id) }), done.contains(now.status) else {
                throw error
            }
            return now
        }
    }

    public func concurrentViewers(broadcastId: String) async throws -> Int64? {
        let reply = try await http.get(.videosList, "videos", [("part", "liveStreamingDetails"), ("id", broadcastId)])
        return reply.items.first?["liveStreamingDetails"]["concurrentViewers"].int64
    }

    public func sendChat(liveChatId: String, text: String) async throws {
        try require(!text.allSatisfy(\.isWhitespace), "空のコメントは送れない")
        let body: JSONValue = [
            "snippet": [
                "liveChatId": .string(liveChatId),
                "type": "textMessageEvent",
                "textMessageDetails": ["messageText": .string(text)],
            ],
        ]
        _ = try await http.write(.chatInsert, .post, "liveChat/messages", [("part", "snippet")], body: body)
    }

    public func deleteChat(messageId: String) async throws {
        _ = try await http.write(.chatDelete, .delete, "liveChat/messages", [("id", messageId)])
    }

    public func ban(liveChatId: String, channelId: String, durationSec: Int64?) async throws -> String {
        try require(durationSec.map { (1...86_400).contains($0) } ?? true, "一時停止は1〜86,400秒")
        var snippet: [String: JSONValue] = [
            "liveChatId": .string(liveChatId),
            "type": durationSec == nil ? "permanent" : "temporary",
            "bannedUserDetails": ["channelId": .string(channelId)],
        ]
        if let durationSec { snippet["banDurationSeconds"] = .string(String(durationSec)) }
        let reply = try await http.write(
            .chatBanInsert, .post, "liveChat/bans", [("part", "snippet")], body: ["snippet": .object(snippet)]
        )
        guard let id = reply["id"].text else { throw YouTubeHTTP.malformed }
        return id
    }

    public func unban(banId: String) async throws {
        _ = try await http.write(.chatBanDelete, .delete, "liveChat/bans", [("id", banId)])
    }

    private func ignoringApiErrors<Result: Sendable>(_ body: () async throws -> Result) async throws -> Result? {
        do {
            return try await body()
        } catch is LiveApiError {
            return nil
        }
    }
}
