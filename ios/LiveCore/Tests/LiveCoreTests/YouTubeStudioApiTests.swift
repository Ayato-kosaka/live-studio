import Foundation
import LiveCoreTesting
import Testing

@testable import LiveCore

@Suite("枠の設定・広告・管理者・数")
struct YouTubeStudioApiTests {
    private struct Rig {
        let time = VirtualTime()
        let http: FakeHTTP
        let ledger: FakeQuotaLedger
        let api: YouTubeStudioApi

        init(_ replies: FakeHTTP.Reply...) {
            http = FakeHTTP(replies)
            ledger = FakeQuotaLedger(time: time)
            api = YouTubeStudioApi(transport: http, session: FakeAuth(), quota: ledger, clock: time, origin: YouTubeOrigin.api)
        }

        func run<Value: Sendable>(_ body: @escaping @Sendable (YouTubeStudioApi) async throws -> Value) throws -> Value {
            try time.run { [api] in try await body(api) }
        }

        func failure<Value: Sendable>(_ body: @escaping @Sendable (YouTubeStudioApi) async throws -> Value) -> LiveApiError? {
            #expect(throws: LiveApiError.self) { try run(body) }
        }
    }

    private static func list(_ items: String...) -> FakeHTTP.Reply { .json(200, "{\"items\":[\(items.joined(separator: ","))]}") }

    private static let broadcast = """
        {"id":"b1","snippet":{"title":"題","description":"前","categoryId":"22","scheduledStartTime":"2026-12-30T10:00:30Z"},\
        "status":{"lifeCycleStatus":"ready","privacyStatus":"unlisted"},\
        "contentDetails":{"closedCaptionsType":"closedCaptionsDisabled","monitorStream":{"enableMonitorStream":false}}}
        """

    private static func ads(on: Bool = true, eligible: Bool = true, cues: String = #""enabled":false"#) -> String {
        """
        {"id":"b1","monetizationDetails":{"adsMonetizationStatus":"\(on ? "on" : "off")",\
        "eligibleForAdsMonetization":\(eligible),"cuepointSchedule":{\(cues)}}}
        """
    }

    @Test func 説明と分類を変えても_題と予定時刻を消さない() throws {
        let rig = Rig(Self.list(Self.broadcast), .json(200, #"{"id":"b1"}"#))
        try rig.run { try await $0.applyDetails(broadcastId: "b1", description: "後", categoryId: "20") }
        #expect(rig.http.lines[1] == "PUT liveBroadcasts?part=id%2Csnippet")
        #expect(rig.http.body(1) == ["id": "b1", "snippet": [
            "title": "題", "description": "後", "categoryId": "20", "scheduledStartTime": "2026-12-30T10:00:30Z",
        ]])
    }

    @Test func 遅延と巻き戻しを_必ず要る欄といっしょに送る() throws {
        let rig = Rig(Self.list(Self.broadcast), .json(200, #"{"id":"b1"}"#))
        try rig.run { try await $0.applyPlayback(broadcastId: "b1", latency: .ultraLow, dvr: false) }
        #expect(rig.http.body(1) == ["id": "b1", "contentDetails": [
            "latencyPreference": "ultraLow", "enableDvr": false, "closedCaptionsType": "closedCaptionsDisabled",
            "monitorStream": ["enableMonitorStream": false],
        ]])
    }

    @Test func サムネイルは絵のまま_送る口へ送る() throws {
        let rig = Rig(.json(200, "{}"))
        let bytes = Data((0..<1_000).map { UInt8(truncatingIfNeeded: $0 * 31) })
        let image = try ThumbnailImage(bytes)
        try rig.run { try await $0.setThumbnail(broadcastId: "b1", image: image) }
        let sent = rig.http.requests[0]
        #expect(sent.url.hasSuffix("/upload/youtube/v3/thumbnails/set?videoId=b1"))
        #expect((sent.method, sent.contentType) == (.post, "image/jpeg"))
        #expect(sent.body == bytes)
        #expect(rig.ledger.calls == [.thumbnailsSet])
        #expect(throws: ContractError.self) { try ThumbnailImage(Data(count: ThumbnailImage.maxBytes + 1)) }
    }

    @Test func 分類は動画に付けられるものだけ() throws {
        let rig = Rig(Self.list(
            #"{"id":"20","snippet":{"title":"ゲーム","assignable":true}}"#, #"{"id":"30","snippet":{"title":"映画","assignable":false}}"#
        ))
        #expect(try rig.run { try await $0.categories(region: "JP", language: "ja") } == [VideoCategory(id: "20", title: "ゲーム")])
    }

    @Test func 予約の取り消し_もう無ければできたことにする() throws {
        let gone = Rig(FakeHTTP.error(404, "liveBroadcastNotFound"))
        try gone.run { try await $0.deleteBroadcast(id: "b1") }
        let started = Rig(FakeHTTP.error(403, "liveBroadcastDeletionNotAllowed"))
        #expect(started.failure { try await $0.deleteBroadcast(id: "b1") }?.kind == .invalidTransition)
    }

    @Test func 広告が使えないときは無いものとする() throws {
        #expect(try Rig(Self.list(#"{"id":"b1"}"#)).run { try await $0.ads(broadcastId: "b1") } == nil)
        #expect(try Rig(Self.list(Self.ads(eligible: false))).run { try await $0.ads(broadcastId: "b1") } == nil)
        #expect(try Rig(FakeHTTP.error(403, "forbidden")).run { try await $0.ads(broadcastId: "b1") } == nil)
        let creator = #""enabled":true,"creatorCuepointConfig":{"scheduleStrategy":"concurrent","repeatIntervalSecs":720}"#
        #expect(try Rig(Self.list(Self.ads(cues: creator))).run { try await $0.ads(broadcastId: "b1") }
            == AdStatus(on: true, schedule: .every(seconds: 720)))
        let youtube = #""enabled":true,"ytOptimizedCuepointConfig":"MEDIUM""#
        #expect(try Rig(Self.list(Self.ads(cues: youtube))).run { try await $0.ads(broadcastId: "b1") }
            == AdStatus(on: true, schedule: .byYouTube))
    }

    @Test func 広告の間隔を変えても_収益化は入ったまま送る() throws {
        for schedule in [AdSchedule.off, .every(seconds: 360)] {
            let rig = Rig(Self.list(Self.ads()), .json(200, Self.ads()))
            _ = try rig.run { try await $0.setAdSchedule(broadcastId: "b1", schedule: schedule) }
            #expect(rig.http.body(1)["monetizationDetails"]["adsMonetizationStatus"] == "on")
            #expect(rig.http.body(1)["monetizationDetails"]["cuepointSchedule"]["enabled"] == .bool(schedule != .off))
        }
        let off = Rig(Self.list(Self.ads(on: false)))
        #expect(off.failure { try await $0.setAdSchedule(broadcastId: "b1", schedule: .off) }?.reason == "adsOff")
        #expect(off.http.requests.count == 1, "切ってある枠には書かない")
        #expect(throws: ContractError.self) { try Rig().run { try await $0.setAdSchedule(broadcastId: "b1", schedule: .every(seconds: 60)) } }
    }

    @Test func いま広告を入れる() throws {
        let rig = Rig(.json(200, #"{"id":"c"}"#), FakeHTTP.error(400, "broadcastNotStreaming"))
        try rig.run { try await $0.insertAd(broadcastId: "b1") }
        #expect(rig.http.lines == ["POST liveBroadcasts/cuepoint?id=b1"])
        #expect(rig.http.body(0) == ["cueType": "cueTypeAd"])
        #expect(rig.failure { try await $0.insertAd(broadcastId: "b1") }?.kind == .invalidTransition)
    }

    @Test func 管理者を任命し_一覧で見て_解除する() throws {
        let item = #"{"id":"m1","snippet":{"moderatorDetails":{"channelId":"UC-a","displayName":"見本"}}}"#
        let rig = Rig(.json(200, item), Self.list(item), .json(204, ""))
        let made = try rig.run { try await $0.addModerator(liveChatId: "chat", channelId: "UC-a") }
        #expect(made == Moderator(id: "m1", channelId: "UC-a", name: "見本"))
        #expect(rig.http.body(0) == ["snippet": ["liveChatId": "chat", "moderatorDetails": ["channelId": "UC-a"]]])
        #expect(try rig.run { try await $0.moderators(liveChatId: "chat") } == [made])
        try rig.run { try await $0.removeModerator(id: made.id) }
        #expect(rig.http.lines[2] == "DELETE liveChat/moderators?id=m1")
        #expect(rig.ledger.calls.map(\.units) == [200, 50, 200])
    }

    @Test func 視聴者数と高評価_隠していれば分からないとする() throws {
        let known = Rig(Self.list(#"{"id":"b1","liveStreamingDetails":{"concurrentViewers":"321"},"statistics":{"likeCount":"45"}}"#))
        #expect(try known.run { try await $0.statistics(broadcastId: "b1") } == LiveStatistics(viewers: 321, likes: 45))
        let hidden = Rig(Self.list(#"{"id":"b1","liveStreamingDetails":{},"statistics":{}}"#))
        #expect(try hidden.run { try await $0.statistics(broadcastId: "b1") } == LiveStatistics(viewers: nil, likes: nil))
    }

    @Test func 終えた配信を新しい順に返す() throws {
        func past(_ id: String, _ time: String) -> String {
            #"{"id":"\#(id)","snippet":{"title":"題","actualStartTime":"\#(time)"},"status":{"lifeCycleStatus":"complete"}}"#
        }
        let rig = Rig(Self.list(past("a", "2026-12-01T00:00:00Z"), past("b", "2026-12-20T00:00:00Z")))
        #expect(try rig.run { try await $0.pastBroadcasts() }.map(\.id) == ["b", "a"])
        #expect(rig.http.lines[0].contains("broadcastStatus=completed"))
    }

    @Test func 設定は既定値を省いて読める() throws {
        let setup = try LiveCasterJSON.decode(BroadcastSetup.self, from: Data(#"{"latency":"LOW"}"#.utf8))
        #expect(setup == (try BroadcastSetup(latency: .low)))
        #expect(setup.changesPlayback)
        #expect(throws: ContractError.self) { try BroadcastSetup(description: String(repeating: "あ", count: 5_001)) }
    }
}
