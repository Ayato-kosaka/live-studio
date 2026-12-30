extension YouTubeHTTP {
    /// `Broadcast` に要る部分。
    static let broadcastParts = "id,snippet,status,contentDetails"

    /// 枠を1つ読む。無ければ `notFound`。
    func broadcast(_ id: String, parts: String = broadcastParts) async throws -> JSONValue {
        let reply = try await get(.broadcastsList, "liveBroadcasts", [("part", parts), ("id", id)])
        guard let item = reply.items.first else { throw LiveApiError(.notFound, reason: "liveBroadcastNotFound") }
        return item
    }

    /// `changes` の部分だけを書き換える。書かなかった欄が消えることがあるので、各部分は `snippet(with:)`・`details(with:)` で組み立てる。
    /// 応答には送った部分しか入らないので、残りは直前に読んだ値で補って返す。
    func updateBroadcast(_ current: JSONValue, _ changes: [String: JSONValue]) async throws -> JSONValue {
        let reply = try await write(
            .broadcastsUpdate, .put, "liveBroadcasts",
            [("part", (["id"] + changes.keys.sorted()).joined(separator: ","))],
            body: .object(changes.merging(["id": current["id"]]) { $1 })
        )
        return .object((current.object ?? [:]).merging(reply.object ?? [:]) { $1 })
    }

    /// 続きのページも読む。取り消し忘れの予約が大量にあっても割り当てを食いつぶさないように、`maxPages` で止める。
    func pages(_ method: ApiMethod, _ path: String, _ query: Query, maxPages: Int = 5) async throws -> [JSONValue] {
        var all: [JSONValue] = []
        var token: String?
        for _ in 0..<maxPages {
            let page = try await get(method, path, query + [("maxResults", "50"), ("pageToken", token)])
            all += page.items
            token = page["nextPageToken"].text
            if token == nil { break }
        }
        return all
    }
}

extension JSONValue {
    /// いまの `snippet` に、`change` で書いた欄だけを上書きしたもの。
    func snippet(with change: [String: JSONValue]) -> JSONValue {
        .object(
            self["snippet"].picking("title", "description", "categoryId", "scheduledStartTime", "scheduledEndTime")
                .merging(change) { $1 }
        )
    }

    /// いまの `contentDetails` のうち必ず書かないといけない欄に、`change` を足したもの。
    func details(with change: [String: JSONValue]) -> JSONValue {
        let details = self["contentDetails"]
        let monitored = details["monitorStream"]["enableMonitorStream"].isTrue
        var monitor: [String: JSONValue] = ["enableMonitorStream": .bool(monitored)]
        if monitored { monitor["broadcastStreamDelayMs"] = .int(details["monitorStream"]["broadcastStreamDelayMs"].int64 ?? 0) }
        // 書かないと、字幕を使っている枠では断られ、360度の枠では設定が外れる。
        let captions = details["closedCaptionsType"] == .null ? "enableClosedCaptions" : "closedCaptionsType"
        var fields = details.picking(captions)
        if details["projection"].text == "360" { fields["projection"] = details["projection"] }
        fields["monitorStream"] = .object(monitor)
        return .object(fields.merging(change) { $1 })
    }

    /// 在る欄だけを抜き出す。
    private func picking(_ names: String...) -> [String: JSONValue] {
        (object ?? [:]).filter { names.contains($0.key) }
    }
}
