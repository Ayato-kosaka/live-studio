import Foundation
import LiveCoreTesting
import Testing

@testable import LiveCore

@Suite("コメントの取得口")
struct ChatSourceTests {
    private static func item(_ id: String, _ snippet: String) -> String {
        #"{"id":"\#(id)","snippet":{"publishedAt":"2026-12-30T10:00:00Z",\#(snippet)}}"#
    }

    private static func said(_ id: String) -> String {
        item(id, #""type":"textMessageEvent","textMessageDetails":{"messageText":"本文\#(id)"}"#)
    }

    private struct Rig {
        let time = VirtualTime()
        let http: FakeHTTP
        let auth = FakeAuth()
        let source: YouTubeChatSource

        init(_ kind: ChatSourceKind, _ replies: [FakeHTTP.Reply]) {
            http = FakeHTTP(replies)
            source = YouTubeChatSource(kind: kind, transport: http, credential: .user(auth), clock: time, origin: YouTubeOrigin.api)
        }

        /// 届いた束と、最後の失敗。
        func read(token: String? = nil) async -> ([ChatPage], ChatSourceError?) {
            var pages: [ChatPage] = []
            do {
                for try await page in source.open(liveChatId: "c", pageToken: token) { pages.append(page) }
                return (pages, nil)
            } catch let error as ChatSourceError {
                return (pages, error)
            } catch {
                Issue.record("約束に無い失敗: \(error)")
                return (pages, nil)
            }
        }
    }

    // ---- 応答の読み方 ----

    @Test func 形の変わった1件があっても_残りを捨てない() throws {
        let text = """
            {"nextPageToken":"n","items":[\(Self.said("1")),3,null,{"id":5},\(Self.item("2", #""type":"superChatEvent""#)),\
            \(Self.item("3", #""type":"superChatEvent","superChatDetails":{"amountMicros":{"x":1},"currency":"JPY"}"#)),\(Self.said("4"))]}
            """
        let page = try ChatApiCodec.decodePage(Data(text.utf8), nowMs: 0)
        #expect(page.events.map(\.id) == ["1", "3", "4"])
        #expect(page.nextPageToken == "n")
        guard case .superChat(let paid) = page.events[1] else { return #expect(Bool(false)) }
        #expect(paid.amount == ChatAmount(micros: 0, currency: "JPY", display: ""), "投げ銭は、額が読めなくても落とさない")
    }

    @Test func 知らない種類は_文があればお知らせとして残す() throws {
        let text = """
            {"items":[\(Self.item("1", #""type":"somethingNewEvent","displayMessage":"新しい応援""#)),\
            \(Self.item("2", #""type":"somethingSilentEvent""#)),\(Self.item("3", #""type":"chatEndedEvent""#))]}
            """
        let page = try ChatApiCodec.decodePage(Data(text.utf8), nowMs: 0)
        #expect(page.events == [.notice(.init(id: "1", publishedAtMs: 1_798_624_800_000, text: "新しい応援"))])
    }

    @Test func 進行中の投票は_itemsに無いときだけ足す() throws {
        let poll = Self.item("p", #""type":"pollEvent","pollDetails":{"metadata":{"questionText":"q","options":[]},"status":"active"}"#)
        for text in [#"{"items":[],"activePollItem":\#(poll)}"#, #"{"items":[\#(poll)],"activePollItem":\#(poll)}"#] {
            #expect(try ChatApiCodec.decodePage(Data(text.utf8), nowMs: 0).events.map(\.id) == ["p"])
        }
    }

    @Test func 応答の形でなければ失敗する() {
        for text in ["[1]", #"{"items":["#, "", "<html>"] {
            #expect(throws: (any Error).self) { try ChatApiCodec.decodePage(Data(text.utf8), nowMs: 0) }
        }
    }

    @Test func 連続の応答は_どこで切れて届いても同じオブジェクトに分かれる() throws {
        let objects = [#"{"a":"か\"}{[\\"}"#, "{}", #"{"b":{"c":[1,{"d":"😀"}]}}"#]
        var random = SeededRandom(7)
        for wire in ["[" + objects.joined(separator: ",\r\n") + "]", objects.joined(separator: "\n"), objects.joined()] {
            for _ in 0..<200 {
                var splitter = JSONObjectSplitter()
                var rest = Data(wire.utf8)[...]
                var out: [String] = []
                while !rest.isEmpty {
                    let chunk = rest.prefix(Int.random(in: 1...5, using: &random))
                    // 先頭の番号が 0 でない切れ端でも読めること。
                    out += try splitter.feed(chunk).map { String(decoding: $0, as: UTF8.self) }
                    rest = rest.dropFirst(chunk.count)
                }
                #expect(out == objects)
                #expect(!splitter.isMidObject)
            }
        }
        var page = JSONObjectSplitter()
        #expect(throws: JSONObjectSplitter.Malformed.self) { try page.feed(Data("<html>".utf8)) }
        var large = JSONObjectSplitter(maxObjectBytes: 8)
        #expect(throws: JSONObjectSplitter.Malformed.self) { try large.feed(Data(#"{"aaaaaaaaaaaa"#.utf8)) }
    }

    // ---- 要求と失敗 ----

    @Test func streamは届くたびに流し_閉じられたら正常に終わる() async {
        let wire = Data("[{\"nextPageToken\":\"1\",\"items\":[\(Self.said("a"))]},\n{\"nextPageToken\":\"2\",\"items\":[\(Self.said("b"))]}]".utf8)
        let rig = Rig(.stream, [.chunks([wire.prefix(90), wire.dropFirst(90)])])
        let (pages, error) = await rig.read(token: "t&1")
        #expect(error == nil)
        #expect(pages.map(\.nextPageToken) == ["1", "2"])
        #expect(pages.flatMap(\.events).map(\.id) == ["a", "b"])
        #expect(rig.http.lines == [
            "GET liveChat/messages/stream?part=id%2Csnippet%2CauthorDetails&liveChatId=c&hl=ja&maxResults=2000&pageToken=t%261",
        ])
        #expect(rig.http.requests[0].headers["Accept-Encoding"] == "identity")
    }

    @Test func listは1つ流して終わる() async {
        let rig = Rig(.poll, [.json(200, #"{"nextPageToken":"n","pollingIntervalMillis":4000,"items":[]}"#)])
        let (pages, error) = await rig.read()
        #expect(pages == [ChatPage(events: [], nextPageToken: "n", pollingIntervalMs: 4_000)])
        #expect(error == nil)
        #expect(rig.http.lines == ["GET liveChat/messages?part=id%2Csnippet%2CauthorDetails&liveChatId=c&hl=ja&maxResults=2000"])
    }

    @Test func 静かなまま時間が過ぎたのは閉じられたのと同じ_途中で切れたら失敗() async {
        let whole = Data(#"{"items":[]}"#.utf8)
        let quiet = await Rig(.stream, [.chunks([whole], failure: .timedOut)]).read()
        #expect(quiet.0.count == 1 && quiet.1 == nil)
        let half = await Rig(.stream, [.chunks([whole, whole.prefix(5)], failure: .timedOut)]).read()
        #expect(half.0.count == 1 && half.1?.kind == .transient)
        let cut = await Rig(.stream, [.chunks([whole.prefix(5)])]).read()
        #expect(cut.1?.kind == .transient)
    }

    @Test(arguments: [
        (403, "liveChatEnded", ChatSourceError.Kind.chatEnded), (403, "liveChatDisabled", .forbidden),
        (404, "liveChatNotFound", .forbidden), (403, "quotaExceeded", .quotaExceeded), (403, "rateLimitExceeded", .rateLimited),
        (400, "pageTokenInvalid", .pageTokenInvalid), (401, "authError", .unauthorized), (500, "backendError", .transient),
        (403, "forbidden", .forbidden),
    ])
    func 失敗を言い換える(status: Int, reason: String, kind: ChatSourceError.Kind) async {
        for source in [ChatSourceKind.stream, .poll] {
            let rig = Rig(source, [FakeHTTP.error(status, reason)])
            let (_, error) = await rig.read()
            #expect(error == ChatSourceError(kind, reason: reason))
            #expect(rig.auth.rejected.count == (status == 401 ? 1 : 0))
        }
    }

    @Test func 口そのものが無ければ_もう一方に替えるよう伝える() async {
        #expect(await Rig(.stream, [.json(404, "")]).read().1?.kind == .unsupported)
        #expect(await Rig(.poll, [.json(404, "")]).read().1?.kind == .forbidden)
        #expect(await Rig(.stream, [.chunks([Data("<html>".utf8)])]).read().1?.kind == .unsupported)
        #expect(await Rig(.poll, [.json(200, "<html>")]).read().1?.kind == .transient)
        #expect(await Rig(.poll, [.lost()]).read().1 == ChatSourceError(.transient, reason: "network"))
    }

    @Test func 成功で始まった応答の途中に届く失敗も読む() async {
        let ended = #"{"error":{"code":403,"errors":[{"reason":"liveChatEnded"}]}}"#
        let rig = Rig(.stream, [.chunks([Data(#"[{"items":[]},"#.utf8), Data("\(ended)]".utf8)])])
        let (pages, error) = await rig.read()
        #expect(pages.count == 1)
        #expect(error?.kind == .chatEnded)
    }

    /// 本物の HTTP の上で、取得口と窓口をつないで流す。
    @Test func 本物のHTTPの上で_開き直しながら全部を1度ずつ受け取る() async throws {
        let opens = Box<[String?]>([])
        let server = try LoopbackServer { request, response in
            let open = opens.value.withLock { opens in
                opens.append(request.query["pageToken"])
                return opens.count - 1
            }
            if open == 1 { return try response.reply(500, "") }
            try response.head(200, headers: ["Content-Type": "application/json"])
            // 前の束の最後の1件を、もう一度送る。
            for n in open * 10..<open * 10 + 10 {
                let items = [max(n - 1, 0), n].map { Self.said("\($0)") }.joined(separator: ",")
                try response.send(Data(#"\#(n % 10 == 0 ? "[" : ","){"nextPageToken":"\#(n)","items":[\#(items)]}"#.utf8))
            }
            try response.send(Data("]".utf8))
            try response.end()
        }
        let clock = SystemLiveClock()
        let transport = URLSessionTransport()
        let sources = [ChatSourceKind.stream, .poll].map {
            YouTubeChatSource(kind: $0, transport: transport, credential: .user(FakeAuth()), clock: clock, origin: server.origin)
        }
        let quota = DailyQuotaLedger(clock: clock, store: NoQuotaStore())
        let hub = DefaultChatHub(
            clock: clock, quota: quota, stream: sources[0], poll: sources[1], pacer: try QuotaPacer(maxPeriodMs: 1), jitter: { _ in 0 }
        )
        let batches = hub.batches(subscriber: "test")
        hub.start(liveChatId: "c")
        var got: [String] = []
        for await batch in batches {
            got += batch.events.map(\.id)
            if got.count >= 40 { break }
        }
        hub.stop()
        #expect(got.prefix(10) == (0..<10).map { "\($0)" }[...])
        #expect(Set(got).count == got.count)
        #expect(opens.value.withLock { $0.prefix(3) } == [nil, "9", "9"])
    }
}

private struct NoQuotaStore: QuotaStore {
    func load() -> QuotaUsage? { nil }
    func save(_ usage: QuotaUsage) {}
}

/// 種が同じなら、いつも同じ並びになる乱数（SplitMix64）。
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: Int) { state = UInt64(truncatingIfNeeded: seed) }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
