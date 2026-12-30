import Foundation
import LiveCoreTesting
import Synchronization
import Testing

@testable import LiveCore

@Suite("型の約束")
struct ContractTests {
    @Test func 既定の画質は仕様どおり() throws {
        let config = QualityConfig()
        #expect(config.target == (try QualityTarget(resolution: .p1080, fps: 30, videoBitrateKbps: 6_000)))
        #expect(config.startBitrateKbps == 6_000)
        #expect(config.recoveryStableMs == 60_000)
        #expect(throws: ContractError.self) { try QualityConfig(recoveryStableMs: 59_999) }
        #expect(throws: ContractError.self) { try QualityConfig(startBitrateKbps: 6_001) }
    }

    @Test func コメントの既定は仕様どおり() {
        #expect(ChatHubConfig().retainedEvents == 2_000)
        #expect(throws: ContractError.self) { try ChatHubConfig(displayIntervalMs: 249) }
    }

    @Test func 連打のギフトと削除は_元のIDと別のものとして扱う() {
        func gift(_ atMs: Int64, _ combo: Int) -> String {
            ChatEvent.gift(.init(id: "g", publishedAtMs: atMs, author: author("x"), name: "花", jewels: 1, comboCount: combo)).dedupeKey
        }
        #expect(gift(0, 1) == gift(9, 1))
        #expect(gift(0, 1) != gift(0, 2))
        #expect(text("a").dedupeKey != ChatEvent.deleted(.init(id: "a", publishedAtMs: 0)).dedupeKey)
    }

    @Test func 題の長さはYouTubeの決まり() {
        #expect(throws: Never.self) { try NewBroadcast(title: String(repeating: "題", count: 100), privacy: .unlisted, madeForKids: false) }
        #expect(throws: ContractError.self) { try NewBroadcast(title: String(repeating: "題", count: 101), privacy: .unlisted, madeForKids: false) }
        #expect(throws: ContractError.self) { try NewBroadcast(title: "　 ", privacy: .unlisted, madeForKids: false) }
    }

    @Test func 効果とフレームの決まり() {
        #expect(EffectSettings().isNeutral)
        #expect((try? EffectSettings(warmth: -0.1))?.isNeutral == false)
        #expect(throws: ContractError.self) { try EffectSettings(smoothing: 1.1) }
        #expect(!EffectSettings { $0.filter = FilterChoice("film") }.needsFace)
        #expect(EffectSettings { $0.shape.chin = -0.1 }.needsFace)
        #expect(EffectSettings { $0.makeup = Makeup("rose", amount: 0) }.isNeutral)
        #expect(throws: ContractError.self) { try EncodedFrame(kind: .audio, data: Data([1]), ptsUs: 0, isKeyFrame: false) }
        func format(_ codec: VideoCodec, _ vps: Data?) throws -> VideoFormat {
            try VideoFormat(width: 2, height: 2, fps: 30, bitrateKbps: 1, sps: Data([1, 2, 3, 4]), pps: Data([1]), codec: codec, vps: vps)
        }
        #expect(throws: ContractError.self) { try format(.hevc, nil) }
        #expect(throws: ContractError.self) { try format(.h264, Data([1])) }
        #expect((try? format(.hevc, Data([1])))?.description == "HEVC 2x2@30 1kbps")
    }

    @Test func つまみの値は幅からはみ出さない() {
        var e = EffectSettings()
        e.shape.slim = -0.5
        e.skin.tone = 9
        e.makeup.lip = 2
        e.smoothing = .nan
        #expect(e.shape.slim == 0 && e.skin.tone == 1 && e.makeup.lip == 1.5 && e.smoothing == 0)
    }

    @Test func 前の版で保存した補正をそのまま読め_書き出して同じに戻る() throws {
        func read(_ json: String) throws -> EffectSettings { try LiveCasterJSON.decode(EffectSettings.self, from: Data(json.utf8)) }
        let old = try read(#"{"smoothing":0.3,"warmth":0.2,"preset":"あたたかく"}"#)
        #expect(try old == EffectSettings(smoothing: 0.3, warmth: 0.2, preset: "あたたかく"))
        var all = old
        all.shape.slim = 0.6
        all.makeup = Makeup("rose")
        all.makeup.lip = 1.5
        all.filter = FilterChoice("film")
        all.accessory = "cat"
        #expect(try LiveCasterJSON.decode(EffectSettings.self, from: LiveCasterJSON.encode(all)) == all)
        #expect(try read(#"{"makeup":{"look":"dew"}}"#).makeup.amount == 0.7)
        #expect(throws: (any Error).self) { try read(#"{"shape":{"slim":1.2}}"#) }
    }

    @Test func 計測の1行は_取れない値を0と書かない() throws {
        let sample = LogRecord.sample(metricSample(1, kbps: 6_100))
        let line = String(decoding: try LiveCasterJSON.encode(sample), as: UTF8.self)
        #expect(line.contains(#""type":"sample""#))
        #expect(!line.contains("batteryC") && !line.contains("\n"))
        #expect(try LiveCasterJSON.decode(LogRecord.self, from: Data(line.utf8)) == sample)
    }

    @Test(arguments: [
        ("1970-01-01T00:00:00Z", Int64(0)), ("2026-12-30T10:00:00Z", 1_798_624_800_000), ("2026-12-30T10:00:00.123456Z", 1_798_624_800_123),
        ("2026-12-30T19:00:00+09:00", 1_798_624_800_000), ("2024-02-29T23:59:59.9Z", 1_709_251_199_900),
    ])
    func 時刻を読む(text: String, expected: Int64) {
        #expect(Timestamp.parse(text) == expected)
    }

    @Test func 読めない時刻はnil() {
        for text in [nil, "", "2026-12-30", "2026-13-01T00:00:00Z", "x026-12-30T10:00:00Z"] {
            #expect(Timestamp.parse(text) == nil, "\(text ?? "nil")")
        }
        #expect(Timestamp.format(1_798_624_800_999) == "2026-12-30T10:00:00Z")
    }

    @Test func 値の移り変わりは_いまの値から始まり_同じ値は知らせない() async {
        let source = StateSource(1)
        var values = source.state.values().makeAsyncIterator()
        #expect(await values.next() == 1)
        source.send(1)
        source.send(2)
        #expect(await values.next() == 2)
        source.send(3)
        source.send(4)
        #expect(await values.next() == 4, "遅い読み手には、いちばん新しい値だけを渡す")
    }

    @Test func 端末の時計は進み_待ちは取り消せる() async throws {
        let clock = SystemLiveClock()
        let before = clock.monotonicMs()
        try await clock.sleep(ms: 20)
        #expect(clock.monotonicMs() - before >= 20)
        #expect(abs(clock.epochMs() - Int64(Date().timeIntervalSince1970 * 1_000)) < 1_000)
        let waiting = Task { try await clock.sleep(ms: 60_000) }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
    }

    @Test func 覚える数には上限があり_くり返し見たものは忘れない() {
        for seed in 0..<20 {
            var random = SeededRandom(seed)
            var keys = RecentKeys(capacity: 50)
            var model: [String] = []
            for _ in 0..<8_000 {
                let key = "\(Int.random(in: 0..<90, using: &random))"
                #expect(keys.add(key) == !model.contains(key))
                model.removeAll { $0 == key }
                model.append(key)
                if model.count > 50 { model.removeFirst() }
            }
            #expect(keys.count == 50)
            #expect(model.allSatisfy(keys.contains))
        }
    }

    // ---- 迷惑なコメントと、非表示・追放 ----

    private static func said(_ id: Int, _ by: String, _ body: String, atMs: Int64? = nil) -> ChatEvent.Text {
        ChatEvent.Text(id: "\(id)", publishedAtMs: atMs ?? Int64(id) * 1_000, author: author(by), text: body)
    }

    @Test func ふつうの会話は選ばない() {
        var detector = SpamDetector()
        for n in 0..<50 { #expect(detector.check(Self.said(n, "u\(n)", "おめでとう！")) == nil) }
        for n in 0..<5 { #expect(detector.check(Self.said(100 + n * 30, "x", "8")) == nil) }
    }

    @Test func 同じ文のくり返しは_全角や空白を変えても選ぶ() {
        var detector = SpamDetector()
        let reasons = ["BUY now", "buy  now", "ＢＵＹ now", "buy now"].enumerated().map { detector.check(Self.said($0, "a", $1))?.reason }
        #expect(reasons == [nil, nil, nil, .repeated])
        #expect(detector.check(Self.said(5, "b", "buy now")) == nil)
    }

    @Test func 短い間の大量の投稿と_使い回しのリンクを選ぶ() {
        var detector = SpamDetector()
        let flood = (1...10).map { detector.check(Self.said($0, "a", "本文\($0)", atMs: Int64($0) * 500))?.reason }
        #expect(flood == Array(repeating: nil, count: 9) + [.flood])
        let copied = ["p", "q", "r"].enumerated().map { detector.check(Self.said(20 + $0, $1, "見て https://spam.example/x"))?.reason }
        #expect(copied == [nil, nil, .copiedLink])
    }

    @Test func 配信者とモデレーターは対象にせず_覚えておく量に上限がある() throws {
        var detector = SpamDetector()
        for n in 0..<20 {
            let staff = ChatAuthor(channelId: "UC-o", displayName: "o", isOwner: n.isMultiple(of: 2), isModerator: !n.isMultiple(of: 2))
            #expect(detector.check(.init(id: "\(n)", publishedAtMs: Int64(n) * 100, author: staff, text: "同じ")) == nil)
        }
        var small = SpamDetector(rules: try SpamRules(remembered: 10))
        for n in 0..<1_000 { _ = small.check(Self.said(n, "u\(n)", "https://a.example/\(n)", atMs: 0)) }
        let again = (0..<4).map { small.check(Self.said(2_000 + $0, "u1", "https://a.example/1", atMs: 0))?.reason }
        #expect(again == [nil, nil, nil, .repeated])
    }

    @Test func 非表示と追放は_YouTubeに効いてから手元も消す() async throws {
        let rig = HubRig(stream: [.pages([page(text("1", by: "x"), text("2", by: "y"), text("3", by: "z"), text("4", by: "z"))], holdMs: 60_000)])
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 1_000)
        let http = FakeHTTP([
            FakeHTTP.error(403, "forbidden"), FakeHTTP.error(404, "liveChatMessageNotFound"), .json(204, ""),
            FakeHTTP.error(403, "quotaExceeded"), .json(200, #"{"id":"ban"}"#),
        ])
        let api = YouTubeLiveApi(transport: http, session: FakeAuth(), quota: rig.ledger, clock: rig.time, origin: YouTubeOrigin.api)
        let moderator = ChatModerator(api: api, hub: rig.hub, liveChatId: "chat")
        await #expect(throws: LiveApiError.self) { try await moderator.hide(messageId: "1") }
        #expect(rig.hub.pin(eventId: "1"), "YouTube で消せていないのに、手元だけ消さない")
        let result = try await moderator.hideAll(messageIds: ["1", "2", "2", "3", "4"])
        #expect(result == ChatModerator.HideResult(hidden: ["1", "2"], stoppedBy: .quotaExceeded))
        #expect(!rig.hub.pin(eventId: "2") && rig.hub.pin(eventId: "3"))
        #expect(try await moderator.ban(channelId: "UC-z") == "ban")
        #expect(!rig.hub.pin(eventId: "4"))
        #expect(http.body(4)["snippet"]["type"] == "permanent")
    }

    // ---- 試験の道具そのもの ----

    @Test func 比べ方が_両OSの決まりどおり() throws {
        func wrong(_ expected: String, _ actual: String) throws -> Int {
            Expect.mismatches(
                try #require(JSONValue.parse(Data(expected.utf8))), try #require(JSONValue.parse(Data(actual.utf8)))
            ).count
        }
        #expect(try wrong(#"{"a":30,"b":{"in":["X","Y"]}}"#, #"{"a":30.0,"b":"Y","c":1}"#) == 0)
        #expect(try wrong(#"{"a":{"lt":10,"gte":5}}"#, #"{"a":10}"#) == 1)
        #expect(try wrong(#"{"a":1}"#, #"{"a":"1"}"#) == 1)
        #expect(try wrong(#"{"a":[1,2]}"#, #"{"a":[2,1]}"#) == 2)
        #expect(try wrong(#"{"a":[1]}"#, #"{"a":[1,1]}"#) == 1)
        #expect(try wrong(#"{"a":null}"#, "{}") == 0)
        #expect(try wrong(#"{"a":{"lt":"x"}}"#, #"{"a":1}"#) == 1)
    }

    @Test func 書き間違えた見本は読まない() throws {
        let good = #"{"name":"n","steps":[{"input":{"type":"tick","atMs":0},"expect":{}}]}"#
        #expect(throws: Never.self) { try TestData.decodeStrictly(ControlCase.self, from: Data(good.utf8)) }
        for (from, to) in [(#""name""#, #""nmae":1,"name""#), (#""atMs":0"#, #""atMs":0,"batteryC":1"#)] {
            let bad = good.replacingOccurrences(of: from, with: to)
            #expect(throws: ContractError.self) { try TestData.decodeStrictly(ControlCase.self, from: Data(bad.utf8)) }
        }
    }
}

func metricSample(_ second: Int, kbps: Int = 6_000) -> MetricSample {
    MetricSample(
        atMs: Int64(second) * 1_000, quality: DefaultQualityController(config: QualityConfig()).state, encodedFps: 30, sentKbps: kbps,
        queuedMs: 50, droppedByEncoder: 0, droppedByNetwork: 0, connected: true
    )
}
