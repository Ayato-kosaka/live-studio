import Foundation
import LiveCoreTesting
import Testing

@testable import LiveCore

@Suite("配信枠の操作")
struct YouTubeLiveApiTests {
    /// 応答と結果。仮の時刻の上で動かすので、やり直しの待ちも一瞬で済む。
    private struct Rig {
        let time = VirtualTime()
        let http: FakeHTTP
        let auth = FakeAuth()
        let ledger: FakeQuotaLedger
        let api: YouTubeLiveApi

        init(_ replies: [FakeHTTP.Reply]) {
            http = FakeHTTP(replies)
            ledger = FakeQuotaLedger(time: time)
            api = YouTubeLiveApi(transport: http, session: auth, quota: ledger, clock: time, origin: YouTubeOrigin.api)
        }

        func run<Value: Sendable>(_ body: @escaping @Sendable (YouTubeLiveApi) async throws -> Value) throws -> Value {
            try time.run { [api] in try await body(api) }
        }

        /// 失敗の種類と理由。
        func failure<Value: Sendable>(_ body: @escaping @Sendable (YouTubeLiveApi) async throws -> Value) -> LiveApiError? {
            #expect(throws: LiveApiError.self) { try run(body) }
        }
    }

    private static func broadcast(
        _ id: String = "b1", status: String = "ready", title: String = "題", start: String = "2026-12-30T10:00:30Z",
        details: String = #""enableAutoStop":false,"boundStreamId":"s1""#
    ) -> String {
        """
        {"id":"\(id)","snippet":{"title":"\(title)","description":"説明","liveChatId":"chat","scheduledStartTime":"\(start)"},\
        "status":{"lifeCycleStatus":"\(status)","privacyStatus":"unlisted"},"contentDetails":{\(details)}}
        """
    }

    private static func list(_ items: String..., next: String? = nil) -> FakeHTTP.Reply {
        let token = next.map { #""nextPageToken":"\#($0)","# } ?? ""
        return .json(200, "{\(token)\"items\":[\(items.joined(separator: ","))]}")
    }

    private static func stream(_ id: String, title: String = "スマートフォン配信", published: String = "2026-01-01T00:00:00Z") -> String {
        """
        {"id":"\(id)","snippet":{"title":"\(title)","publishedAt":"\(published)"},"cdn":{"ingestionType":"rtmp",\
        "resolution":"variable","ingestionInfo":{"streamName":"key-\(id)","rtmpsIngestionAddress":"rtmps://x.invalid/live2"}},\
        "status":{"streamStatus":"active","healthStatus":{"status":"bad","configurationIssues":[{"type":"videoIngestionStarved"}]}}}
        """
    }

    @Test func 配信枠を読む() throws {
        let rig = Rig([Self.list(Self.broadcast(start: "1970-01-01T00:00:00Z"))])
        let found = try rig.run { try await $0.activeBroadcasts() }
        #expect(found == [Broadcast(
            id: "b1", title: "題", privacy: .unlisted, status: .ready, boundStreamId: "s1", liveChatId: "chat"
        )])
        #expect(rig.http.lines == [
            "GET liveBroadcasts?part=id%2Csnippet%2Cstatus%2CcontentDetails&broadcastStatus=active&maxResults=50",
        ])
        #expect(rig.http.requests[0].headers == ["Authorization": "Bearer token-0"])
        #expect(rig.ledger.calls == [.broadcastsList])
    }

    @Test func 続きのページも読むが_5ページで打ち切る() throws {
        let rig = Rig((0..<6).map { Self.list(Self.broadcast("b\($0)"), next: "n\($0)") })
        let found = try rig.run { try await $0.upcomingBroadcasts() }
        #expect(found.map(\.id) == ["b0", "b1", "b2", "b3", "b4"])
        #expect(rig.http.lines[1].hasSuffix("&pageToken=n0"))
    }

    @Test func 新しい枠は_自動で始まり自動では終わらない() throws {
        let rig = Rig([.json(200, Self.broadcast())])
        let request = try NewBroadcast(title: "散歩", privacy: .unlisted, madeForKids: false, description: "夕方")
        _ = try rig.run { try await $0.createBroadcast(request) }
        let body = rig.http.body(0)
        #expect(Expect.mismatches([
            "snippet": ["title": "散歩", "description": "夕方", "scheduledStartTime": "2026-12-30T10:00:30Z"],
            "status": ["privacyStatus": "unlisted", "selfDeclaredMadeForKids": false],
            "contentDetails": ["enableAutoStart": true, "enableAutoStop": false, "monitorStream": ["enableMonitorStream": false]],
        ], body) == [])
    }

    @Test func 応答が失われても_同じ枠を2つ作らない() throws {
        let request = try NewBroadcast(title: "題", privacy: .unlisted, madeForKids: false)
        let made = Rig([.lost(), Self.list(Self.broadcast("other", title: "別"), Self.broadcast("b9"))])
        #expect(try made.run { try await $0.createBroadcast(request) }.id == "b9")
        #expect(made.http.requests.count(where: { $0.method == .post }) == 1)

        let missing = Rig([.lost(), Self.list()])
        #expect(missing.failure { try await $0.createBroadcast(request) }?.kind == .transient)
        #expect(missing.http.requests.count(where: { $0.method == .post }) == 1)
    }

    @Test func 題だけを変えても_ほかの欄を消さない() throws {
        let rig = Rig([
            Self.list(Self.broadcast(status: "live")),
            .json(200, #"{"id":"b1","snippet":{"title":"新","scheduledStartTime":"2026-12-30T10:00:30Z"}}"#),
        ])
        let changed = try rig.run { try await $0.updateBroadcast(id: "b1", title: "新", privacy: nil) }
        #expect(changed.title == "新")
        #expect(changed.status == .live)
        #expect(rig.http.lines[1] == "PUT liveBroadcasts?part=id%2Csnippet")
        #expect(rig.http.body(1) == [
            "id": "b1", "snippet": ["title": "新", "description": "説明", "scheduledStartTime": "2026-12-30T10:00:30Z"],
        ])
    }

    @Test func 変えるものが無ければ_書く要求を送らない() throws {
        let rig = Rig([Self.list(Self.broadcast())])
        _ = try rig.run { try await $0.updateBroadcast(id: "b1", title: nil, privacy: nil) }
        #expect(rig.http.requests.count == 1)
        #expect(throws: ContractError.self) { try rig.run { try await $0.updateBroadcast(id: "b1", title: " ", privacy: nil) } }
    }

    @Test func 自動終了だけを切り_ほかの設定を写して返す() throws {
        let details = """
            "enableAutoStop":true,"enableAutoStart":true,"closedCaptionsType":"closedCaptionsEmbedded","projection":"360",\
            "monitorStream":{"enableMonitorStream":true,"broadcastStreamDelayMs":2000}
            """
        let rig = Rig([Self.list(Self.broadcast(details: details)), .json(200, #"{"id":"b1","contentDetails":{"enableAutoStop":false}}"#)])
        #expect(try rig.run { try await $0.disableAutoStop(id: "b1") }.autoStop == false)
        #expect(rig.http.body(1) == ["id": "b1", "contentDetails": [
            "enableAutoStop": false, "closedCaptionsType": "closedCaptionsEmbedded", "projection": "360",
            "monitorStream": ["enableMonitorStream": true, "broadcastStreamDelayMs": .int(2_000)],
        ]])

        let already = Rig([Self.list(Self.broadcast())])
        _ = try already.run { try await $0.disableAutoStop(id: "b1") }
        #expect(already.http.requests.count == 1)
    }

    @Test func 映像の入口は_このアプリのいちばん古いものを使い回す() throws {
        let rig = Rig([Self.list(
            Self.stream("a", title: "別のソフト"), Self.stream("new", published: "2026-06-01T00:00:00Z"), Self.stream("old")
        )])
        let found = try rig.run { try await $0.reusableStream() }
        #expect(found.id == "old")
        #expect(found.streamKey.value == "key-old")
        #expect((found.status, found.health) == (.active, .bad))
        #expect(found.issues == ["videoIngestionStarved"])
        #expect(!"\(found)".contains("key-old"))
    }

    @Test func 映像の入口が無ければ作る() throws {
        let rig = Rig([Self.list(), .json(200, Self.stream("made"))])
        #expect(try rig.run { try await $0.reusableStream() }.id == "made")
        #expect(rig.http.body(1)["cdn"] == ["ingestionType": "rtmp", "resolution": "variable", "frameRate": "variable"])
        let lost = Rig([Self.list(), .lost(), Self.list(Self.stream("made"))])
        #expect(try lost.run { try await $0.reusableStream() }.id == "made")
    }

    @Test func 始めるとき_テスト中を通す設定ならそれを待つ() throws {
        let monitored = #""monitorStream":{"enableMonitorStream":true}"#
        let rig = Rig([
            Self.list(Self.broadcast(status: "ready", details: monitored)),
            .json(200, Self.broadcast(status: "testStarting", details: monitored)),
            Self.list(Self.broadcast(status: "testStarting", details: monitored)),
            Self.list(Self.broadcast(status: "testing", details: monitored)),
            .json(200, Self.broadcast(status: "liveStarting")),
        ])
        #expect(try rig.run { try await $0.goLive(broadcastId: "b1") }.status == .liveStarting)
        #expect(rig.time.monotonicMs() == 2_000)
        #expect(rig.http.lines[1].contains("broadcastStatus=testing"))
        #expect(rig.http.lines[4].contains("broadcastStatus=live"))
    }

    @Test func もう始まっていれば_始める要求を送らない() throws {
        let rig = Rig([Self.list(Self.broadcast(status: "live"))])
        #expect(try rig.run { try await $0.goLive(broadcastId: "b1") }.status == .live)
        #expect(rig.http.requests.count == 1)
    }

    @Test func 断られても_もう移っていれば成功とみなす() throws {
        let rig = Rig([
            Self.list(Self.broadcast(status: "live")), FakeHTTP.error(403, "redundantTransition"), Self.list(Self.broadcast(status: "complete")),
        ])
        #expect(try rig.run { try await $0.complete(broadcastId: "b1") }.status == .complete)

        let inactive = Rig([
            Self.list(Self.broadcast()), FakeHTTP.error(403, "errorStreamInactive"), Self.list(Self.broadcast()),
        ])
        #expect(inactive.failure { try await $0.goLive(broadcastId: "b1") }
            == LiveApiError(.invalidTransition, reason: "errorStreamInactive"))
    }

    @Test func 読むだけの要求は2回までやり直し_書く要求はやり直さない() throws {
        let read = Rig([.lost(), .json(503, ""), Self.list(Self.broadcast())])
        #expect(try read.run { try await $0.broadcast(id: "b1") }.id == "b1")
        #expect(read.time.monotonicMs() == 2_000)
        #expect(read.ledger.calls.count == 3, "失敗した要求も割り当てを使う")

        let down = Rig([.lost(), .lost(), .lost()])
        #expect(down.failure { try await $0.broadcast(id: "b1") } == LiveApiError(.transient, reason: "network"))

        let write = Rig([.json(500, "")])
        #expect(write.failure { try await $0.sendChat(liveChatId: "c", text: "こんにちは") }?.kind == .transient)
        #expect(write.http.requests.count == 1)
    }

    @Test func 認可が切れていたら1回だけ取り直す() throws {
        let once = Rig([FakeHTTP.error(401, "authError"), Self.list(Self.broadcast())])
        _ = try once.run { try await $0.broadcast(id: "b1") }
        #expect(once.auth.rejected == [Secret("token-0")])
        #expect(once.http.requests[1].headers["Authorization"] == "Bearer token-1")

        let twice = Rig([FakeHTTP.error(401, "authError"), FakeHTTP.error(401, "authError")])
        #expect(twice.failure { try await $0.broadcast(id: "b1") }?.kind == .unauthorized)
        #expect(twice.http.requests.count == 2)
    }

    @Test(arguments: [
        (403, "quotaExceeded", LiveApiError.Kind.quotaExceeded), (403, "rateLimitExceeded", .rateLimited),
        (403, "liveStreamingNotEnabled", .liveNotEnabled), (404, "liveBroadcastNotFound", .notFound),
        (403, "insufficientLivePermissions", .forbidden), (400, "titleRequired", .invalidRequest),
        (302, "x", .transient), (429, "x", .rateLimited),
    ])
    func 失敗の理由を言い換える(status: Int, reason: String, kind: LiveApiError.Kind) {
        let rig = Rig(Array(repeating: FakeHTTP.error(status, reason), count: 3))
        #expect(rig.failure { try await $0.myChannel() } == LiveApiError(kind, reason: reason))
        #expect((rig.ledger.remaining() == 0) == (kind == .quotaExceeded))
    }

    @Test func 応答が壊れていたら_成功とみなさない() {
        let read = Rig(Array(repeating: .json(200, "<html>"), count: 3))
        #expect(read.failure { try await $0.myChannel() } == LiveApiError(.transient, reason: "malformedResponse"))
        let empty = Rig([Self.list()])
        #expect(empty.failure { try await $0.myChannel() }?.kind == .notFound)
    }

    @Test func コメントの送信と非表示と追放() throws {
        let rig = Rig([.json(200, "{}"), .json(204, ""), .json(200, #"{"id":"ban1"}"#), .json(204, "")])
        let id = try rig.run { api in
            try await api.sendChat(liveChatId: "c", text: "ありがとう & また")
            try await api.deleteChat(messageId: "m+1")
            let id = try await api.ban(liveChatId: "c", channelId: "UC-x", durationSec: 300)
            try await api.unban(banId: id)
            return id
        }
        #expect(id == "ban1")
        #expect(rig.http.body(0)["snippet"]["textMessageDetails"]["messageText"] == "ありがとう & また")
        #expect(rig.http.lines[1...] == [
            "DELETE liveChat/messages?id=m%2B1", "POST liveChat/bans?part=snippet", "DELETE liveChat/bans?id=ban1",
        ])
        #expect(rig.http.body(2)["snippet"] == [
            "liveChatId": "c", "type": "temporary", "bannedUserDetails": ["channelId": "UC-x"], "banDurationSeconds": "300",
        ])
        #expect(rig.ledger.calls == [.chatInsert, .chatDelete, .chatBanInsert, .chatBanDelete])
        #expect(throws: ContractError.self) { try rig.run { try await $0.sendChat(liveChatId: "c", text: "\n ") } }
        #expect(throws: ContractError.self) {
            try rig.run { try await $0.ban(liveChatId: "c", channelId: "x", durationSec: 90_000) }
        }
    }

    @Test func 視聴者の数は_文字で返っても読み_隠していればnil() throws {
        let rig = Rig([.json(200, #"{"items":[{"liveStreamingDetails":{"concurrentViewers":"10000"}}]}"#), Self.list("{}")])
        #expect(try rig.run { try await $0.concurrentViewers(broadcastId: "b1") } == 10_000)
        #expect(try rig.run { try await $0.concurrentViewers(broadcastId: "b1") } == nil)
    }

    @Test func ログインなしで_公開の配信を見つける() throws {
        let time = VirtualTime()
        let http = FakeHTTP(#"{"items":[{"snippet":{"title":"題"},"liveStreamingDetails":{"activeLiveChatId":"chat"}}]}"#, #"{"items":[]}"#)
        let lookup = PublicLiveLookup(
            transport: http, key: .key(Secret("k"), headers: ["X-Ios-Bundle-Identifier": "a.b"]),
            quota: FakeQuotaLedger(time: time), clock: time, origin: YouTubeOrigin.api
        )
        let found = try time.run { try await lookup.find("https://youtu.be/abcdefghijk?t=1") }
        #expect(found == PublicLive(videoId: "abcdefghijk", title: "題", liveChatId: "chat"))
        #expect(http.requests[0].headers == ["X-Goog-Api-Key": "k", "X-Ios-Bundle-Identifier": "a.b"])
        #expect(!http.requests[0].url.contains("key="))
        #expect(#expect(throws: LiveApiError.self) { try time.run { try await lookup.find("abcdefghijk") } }?.kind == .notFound)
        #expect(#expect(throws: LiveApiError.self) { try time.run { try await lookup.find("https://x.invalid/") } }?.kind == .invalidRequest)
        #expect(http.requests.count == 2, "読めない形なら要求を送らない")
    }

    @Test func 動画のURLのいろいろな形() {
        for text in [
            "abcdefghijk", " https://www.youtube.com/watch?v=abcdefghijk&t=3 ", "youtube.com/live/abcdefghijk?si=x",
            "https://m.youtube.com/watch?app=desktop&v=abcdefghijk", "https://youtu.be/abcdefghijk",
            "https://studio.youtube.com/video/abcdefghijk/livestreaming", "http://www.youtube.com/embed/abcdefghijk",
        ] {
            #expect(YouTubeURL.videoId(text) == "abcdefghijk", "\(text)")
        }
        for text in [
            "", "短い", "https://example.com/watch?v=abcdefghijk", "https://notyoutube.com/live/abcdefghijk",
            "https://www.youtube.com/@name", "ftp://youtu.be/abcdefghijk", "https://www.youtube.com/watch?v=abc",
        ] {
            #expect(YouTubeURL.videoId(text) == nil, "\(text)")
        }
    }
}
