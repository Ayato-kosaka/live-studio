/// YouTube Data API v3 による `StudioApi`。
/// 欄と条件の出所: https://developers.google.com/youtube/v3/live/docs と https://developers.google.com/youtube/v3/docs （2026-12-30 確認）
public final class YouTubeStudioApi: StudioApi {
    /// 収益化の欄は、使えないチャンネルで断られることがある。ほかの操作を巻き込まないように、必ず分けて読む。
    private static let adParts = "id,monetizationDetails"

    private let http: YouTubeHTTP

    public init(
        transport: any HTTPTransport,
        session: any AuthSession,
        quota: any QuotaLedger,
        clock: any LiveClock,
        origin: String = YouTubeOrigin.api
    ) {
        http = YouTubeHTTP(transport: transport, credential: .user(session), quota: quota, origin: origin, clock: clock)
    }

    // MARK: 枠の設定

    public func categories(region: String, language: String) async throws -> [VideoCategory] {
        let reply = try await http.get(
            .videoCategoriesList, "videoCategories", [("part", "id,snippet"), ("regionCode", region), ("hl", language)]
        )
        // 一覧には、動画に付けられないもの（映画・予告編 など）も入っている。
        return reply.items.filter { $0["snippet"]["assignable"].isTrue }.compactMap { item in
            guard let id = item["id"].text, let title = item["snippet"]["title"].text else { return nil }
            return VideoCategory(id: id, title: title)
        }
    }

    public func applyDetails(broadcastId: String, description: String, categoryId: String?) async throws {
        let current = try await http.broadcast(broadcastId)
        var change: [String: JSONValue] = ["description": .string(description)]
        if let categoryId { change["categoryId"] = .string(categoryId) }
        _ = try await http.updateBroadcast(current, ["snippet": current.snippet(with: change)])
    }

    public func applyPlayback(broadcastId: String, latency: Latency, dvr: Bool) async throws {
        let current = try await http.broadcast(broadcastId)
        let name = switch latency {
        case .normal: "normal"
        case .low: "low"
        case .ultraLow: "ultraLow"
        }
        let details = current.details(with: ["latencyPreference": .string(name), "enableDvr": .bool(dvr)])
        _ = try await http.updateBroadcast(current, ["contentDetails": details])
    }

    public func setThumbnail(broadcastId: String, image: ThumbnailImage) async throws {
        try await http.upload(
            .thumbnailsSet, "thumbnails/set", [("videoId", broadcastId)], data: image.data, contentType: image.format.rawValue
        )
    }

    public func deleteBroadcast(id: String) async throws {
        do {
            _ = try await http.write(.broadcastsDelete, .delete, "liveBroadcasts", [("id", id)])
        } catch let error as LiveApiError where error.kind == .notFound {}
    }

    // MARK: 広告

    public func ads(broadcastId: String) async throws -> AdStatus? {
        do {
            return AdStatus(try await http.broadcast(broadcastId, parts: Self.adParts))
        } catch let error as LiveApiError where error.kind == .forbidden || error.kind == .invalidRequest {
            // 収益化していないチャンネルが欄ごと断られるときも、使えないのと同じ。
            return nil
        }
    }

    public func insertAd(broadcastId: String) async throws {
        _ = try await http.write(
            .broadcastsInsertCuepoint, .post, "liveBroadcasts/cuepoint", [("id", broadcastId)], body: ["cueType": "cueTypeAd"]
        )
    }

    public func setAdSchedule(broadcastId: String, schedule: AdSchedule) async throws -> AdStatus {
        try require(schedule != .byYouTube, "YouTube に任せる設定は Studio で選ぶ")
        if case .every(let seconds) = schedule { try require(AdSchedule.seconds.contains(seconds), "間隔は6〜60分") }
        let current = try await http.broadcast(broadcastId, parts: Self.adParts)
        guard let status = AdStatus(current) else { throw LiveApiError(.forbidden, reason: "notEligibleForAds") }
        guard status.on else { throw LiveApiError(.invalidTransition, reason: "adsOff") }
        var cues: [String: JSONValue] = ["enabled": false]
        if case .every(let seconds) = schedule {
            let before = current["monetizationDetails"]["cuepointSchedule"]["creatorCuepointConfig"]
            cues = [
                "enabled": true,
                "creatorCuepointConfig": [
                    "scheduleStrategy": .string(before["scheduleStrategy"].text ?? "concurrent"),
                    "repeatIntervalSecs": .int(Int64(seconds)),
                ],
            ]
        }
        let reply = try await http.write(
            .broadcastsUpdate, .put, "liveBroadcasts", [("part", Self.adParts)],
            body: [
                "id": current["id"],
                // 書かないと断られ、off と書くと収益化が切れる。読んだときに on だった枠だけに、on のまま送る。
                "monetizationDetails": ["adsMonetizationStatus": "on", "cuepointSchedule": .object(cues)],
            ]
        )
        return AdStatus(reply) ?? AdStatus(on: true, schedule: schedule)
    }

    // MARK: 管理者

    public func moderators(liveChatId: String) async throws -> [Moderator] {
        try await http.pages(
            .chatModeratorsList, "liveChat/moderators", [("part", "id,snippet"), ("liveChatId", liveChatId)], maxPages: 2
        ).compactMap(Moderator.init)
    }

    public func addModerator(liveChatId: String, channelId: String) async throws -> Moderator {
        let body: JSONValue = [
            "snippet": ["liveChatId": .string(liveChatId), "moderatorDetails": ["channelId": .string(channelId)]],
        ]
        let reply = try await http.write(
            .chatModeratorsInsert, .post, "liveChat/moderators", [("part", "id,snippet")], body: body
        )
        guard let made = Moderator(reply) else { throw YouTubeHTTP.malformed }
        return made
    }

    public func removeModerator(id: String) async throws {
        _ = try await http.write(.chatModeratorsDelete, .delete, "liveChat/moderators", [("id", id)])
    }

    // MARK: 数

    public func statistics(broadcastId: String) async throws -> LiveStatistics {
        let reply = try await http.get(.videosList, "videos", [("part", "liveStreamingDetails,statistics"), ("id", broadcastId)])
        let video = reply.items.first
        return LiveStatistics(
            viewers: video?["liveStreamingDetails"]["concurrentViewers"].int64,
            likes: video?["statistics"]["likeCount"].int64
        )
    }

    public func pastBroadcasts() async throws -> [Broadcast] {
        let found = try await http.pages(
            .broadcastsList, "liveBroadcasts",
            [("part", YouTubeHTTP.broadcastParts), ("broadcastStatus", "completed")], maxPages: 1
        ).map { try Broadcast($0) }
        func startedAt(_ broadcast: Broadcast) -> Int64 { broadcast.actualStartMs ?? broadcast.scheduledStartMs ?? 0 }
        return found.sorted { startedAt($0) > startedAt($1) }
    }
}

extension AdStatus {
    fileprivate init?(_ broadcast: JSONValue) {
        let details = broadcast["monetizationDetails"]
        guard details["eligibleForAdsMonetization"].isTrue else { return nil }
        let cues = details["cuepointSchedule"]
        let schedule: AdSchedule =
            if !cues["enabled"].isTrue {
                .off
            } else if let seconds = cues["creatorCuepointConfig"]["repeatIntervalSecs"].int64, let exact = Int(exactly: seconds),
                      AdSchedule.seconds.contains(exact) {
                .every(seconds: exact)
            } else {
                .byYouTube
            }
        self.init(on: details["adsMonetizationStatus"].text == "on", schedule: schedule)
    }
}

extension Moderator {
    fileprivate init?(_ item: JSONValue) {
        let details = item["snippet"]["moderatorDetails"]
        guard let id = item["id"].text, let channelId = details["channelId"].text else { return nil }
        self.init(id: id, channelId: channelId, name: details["displayName"].text ?? "")
    }
}
