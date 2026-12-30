// YouTube の応答と、アプリの型の行き来。必ず在るはずの欄が無ければ `YouTubeHTTP.malformed`。

extension Privacy {
    var apiName: String { rawValue.lowercased() }
}

extension JSONValue {
    var items: [JSONValue] { self["items"].array.filter { $0.object != nil } }

    var time: Int64? { Timestamp.parse(text) }
}

extension Broadcast {
    init(_ json: JSONValue) throws {
        let snippet = json["snippet"]
        let details = json["contentDetails"]
        guard let id = json["id"].text else { throw YouTubeHTTP.malformed }
        let status: BroadcastStatus = switch json["status"]["lifeCycleStatus"].text {
        case "created": .created
        case "ready": .ready
        case "testStarting": .testStarting
        case "testing": .testing
        case "liveStarting": .liveStarting
        case "live": .live
        case "complete": .complete
        case "revoked": .revoked
        default: throw YouTubeHTTP.malformed
        }
        let privacy: Privacy = switch json["status"]["privacyStatus"].text {
        case "public": .public
        case "unlisted": .unlisted
        // 分からないときは、公開だと言わない。
        default: .private
        }
        self.init(
            id: id,
            title: snippet["title"].text ?? "",
            privacy: privacy,
            status: status,
            boundStreamId: details["boundStreamId"].text,
            liveChatId: snippet["liveChatId"].text,
            // Studio で時刻を決めずに作った枠は 1970-01-01 が入っている。
            scheduledStartMs: snippet["scheduledStartTime"].time.flatMap { $0 > 0 ? $0 : nil },
            actualStartMs: snippet["actualStartTime"].time,
            autoStop: details["enableAutoStop"].isTrue
        )
    }
}

extension IngestStream {
    /// `rtmpsIngestionAddress` が無い古い入口のための既定（仕様2章）。
    private static let defaultRtmpsUrl = "rtmps://a.rtmps.youtube.com:443/live2"

    init(_ json: JSONValue) throws {
        let info = json["cdn"]["ingestionInfo"]
        let health = json["status"]["healthStatus"]
        guard let id = json["id"].text, let key = info["streamName"].text else { throw YouTubeHTTP.malformed }
        let status: IngestStatus = switch json["status"]["streamStatus"].text {
        case "active": .active
        case "ready", "created": .ready
        default: .inactive
        }
        let level: IngestHealth = switch health["status"].text {
        case "good": .good
        case "ok": .ok
        case "bad": .bad
        default: .noData
        }
        self.init(
            id: id,
            rtmpsUrl: info["rtmpsIngestionAddress"].text ?? Self.defaultRtmpsUrl,
            backupRtmpsUrl: info["rtmpsBackupIngestionAddress"].text,
            streamKey: Secret(key),
            status: status,
            health: level,
            issues: health["configurationIssues"].array.compactMap { $0["type"].text }
        )
    }
}
