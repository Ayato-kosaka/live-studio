import LiveCoreTesting
import Synchronization
import Testing

@testable import LiveCore

@Suite("コメントの窓口")
struct ChatHubTests {
    private static func fail(_ kind: ChatSourceError.Kind, retryAfterMs: Int64? = nil, after: [ChatPage] = []) -> ScriptedChatSource.Step {
        .fail(ChatSourceError(kind, retryAfterMs: retryAfterMs), after: after)
    }

    @Test func 開き直しは続きの位置から_割り当ては開くたびに1回() {
        let rig = HubRig(stream: [.pages([page(text("1"), token: "A"), page(text("2"), token: "B")], holdMs: 10_000)])
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 10_100)
        #expect(rig.stream.tokens == [nil, "B"])
        #expect(rig.ledger.calls == [.chatStreamList, .chatStreamList])
        #expect(rig.delivered.map(\.id) == ["1", "2"])
    }

    @Test func 画面の更新は毎秒4回まで_普通のコメントだけ間引き_投げ銭は全部出す() {
        let pages = (0..<10).map { s in
            ScriptedChatSource.Step.pages(
                [ChatPage(events: (0..<500).map { $0 % 100 == 0 ? superChat("s\(s)-\($0)") : text("t\(s)-\($0)") }, nextPageToken: "x")],
                holdMs: 1_000
            )
        }
        let rig = HubRig(stream: pages)
        let shown = rig.hub.display
        let counter = Counter()
        rig.time.launch { for await _ in shown.values() { counter.add() } }
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 80_000)
        #expect(counter.count <= 80 * 4 + 1)
        #expect(rig.hub.state.value.received == 5_000)
        #expect(rig.delivered.count == 5_000)
        let display = rig.hub.display.value
        #expect(display.events.count(where: \.isSupport) == 50)
        let texts = display.events.count(where: \.isText)
        #expect(Int64(texts) + display.skippedTexts == 4_950)
        #expect((1...400).contains(texts))
    }

    @Test func 画面の1回の更新で足す普通のコメントは上限まで() {
        let rig = HubRig(stream: [.pages([ChatPage(events: (0..<100).map { text("\($0)") }, nextPageToken: "x")], holdMs: 60_000)])
        let sizes = Mutex<[Int64]>([])
        rig.hub.start(liveChatId: "chat")
        for _ in 0..<20 {
            rig.time.advance(ms: 250)
            sizes.withLock { $0.append(Int64(rig.hub.display.value.events.count)) }
        }
        #expect(rig.hub.display.value.events.map(\.id) == (60..<100).map { "\($0)" })
        #expect(sizes.withLock { $0.gaps }.allSatisfy { $0 <= 10 })
    }

    @Test func 保持は普通のコメントと投げ銭で別に数え_それぞれ新しい順に上限まで() throws {
        let config = try ChatHubConfig(retainedEvents: 20, retainedSupport: 12, dedupeWindow: 100)
        let rig = HubRig(
            stream: (0..<30).map { s in
                .pages([ChatPage(events: (0..<10).map { $0 == 0 ? superChat("s\(s)") : text("t\(s)-\($0)") }, nextPageToken: "x")], holdMs: 10_000)
            },
            config: config
        )
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 310_000)
        let shown = rig.hub.display.value.events
        #expect(shown.filter(\.isSupport).map(\.id) == (18..<30).map { "s\($0)" })
        #expect(rig.hub.state.value.receivedSupport == 30, "一覧から外しても、数は変わらない")
        #expect(shown.count(where: \.isText) == 20)
        #expect(shown.last?.id == "t29-9")
    }

    @Test func 普通のコメントが大量に流れた後で_固定中の投げ銭が再び届いても二度渡さない() throws {
        let rig = HubRig(
            stream: [
                .pages([page(superChat("big"))], holdMs: 10_000),
                .pages([ChatPage(events: (0..<500).map { text("\($0)") }, nextPageToken: "x")], holdMs: 10_000),
                .pages([page(superChat("big"))], holdMs: 10_000),
            ],
            config: try ChatHubConfig(retainedEvents: 10, retainedSupport: 10, dedupeWindow: 50)
        )
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 31_000)
        #expect(rig.delivered.count { $0.id == "big" } == 1)
        #expect(rig.hub.state.value.duplicates == 1)
    }

    @Test func 遅い受け手がいても_ほかの受け手と取得は止まらない() throws {
        let rig = HubRig(
            stream: (0..<5).map { s in
                .pages([ChatPage(events: (0..<10).map { $0 == 0 ? superChat("s\(s)") : text("t\(s)-\($0)") }, nextPageToken: "x")], holdMs: 10_000)
            },
            config: try ChatHubConfig(subscriberCapacity: 10)
        )
        let batches = rig.hub.batches(subscriber: "slow")
        let time = rig.time
        let box = Box<[ChatBatch]>([])
        withExtendedLifetime(rig) {
            time.launch {
                for await batch in batches {
                    box.value.withLock { $0.append(batch) }
                    if box.value.withLock({ $0.count }) == 1 { try? await time.sleep(ms: 100_000) }
                }
            }
            rig.hub.start(liveChatId: "chat")
            time.advance(ms: 60_000)
            #expect(rig.delivered.count == 50)
            #expect(box.value.withLock { $0.count } == 1)
            time.advance(ms: 60_000)
        }
        let got = box.value.withLock { $0 }
        try #require(got.count == 2)
        #expect(got[1].missedTexts == 30)
        #expect(got[1].events.filter(\.isSupport).map(\.id) == ["s1", "s2", "s3", "s4"])
        #expect(got[1].events.count == 10)
        #expect((rig.hub.takeMaxDeliveryLagMs() ?? 0) >= 80_000)
        #expect(rig.hub.takeMaxDeliveryLagMs() == nil)
    }

    @Test func 手元の削除と追放はすぐ効き_後から届いた分も出さない() {
        let rig = HubRig(stream: [
            .pages([page(text("1", by: "x"), text("2", by: "y"), superChat("3", by: "x"))], holdMs: 10_000),
            .pages([page(text("4", by: "x"), text("5", by: "y"))], holdMs: 10_000),
        ])
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 500)
        #expect(rig.hub.pin(eventId: "1"))
        rig.hub.removeLocally(eventId: "2")
        #expect(rig.hub.pinned.value?.id == "1")
        rig.hub.removeAuthorLocally(channelId: "UC-x")
        #expect(rig.hub.pinned.value == nil)
        #expect(!rig.hub.pin(eventId: "1"))
        rig.time.advance(ms: 20_000)
        #expect(rig.hub.display.value.events.map(\.id) == ["5"])
        #expect(rig.delivered.count == 5, "記録には全部渡す")
    }

    @Test func このアプリの中だけで隠した人は_固定からも消えて出てこず_記録には渡し_戻すと続きから見える() throws {
        let x = try #require(text("0", by: "x").author)
        let rig = HubRig(stream: [
            .pages([page(text("1", by: "x"), text("2", by: "y"))], holdMs: 10_000),
            .pages([page(text("3", by: "x"), superChat("4", by: "x"), text("5", by: "y"))], holdMs: 10_000),
            .pages([page(text("6", by: "x"))], holdMs: 10_000),
        ])
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 1_000)
        #expect(rig.hub.pin(eventId: "1"))
        rig.hub.hideAuthor(x)
        rig.hub.hideAuthor(x)
        #expect(rig.hub.hidden.value == [x])
        #expect(rig.hub.pinned.value == nil)
        #expect(!rig.hub.pin(eventId: "1"))
        rig.time.advance(ms: 10_000)
        #expect(rig.hub.display.value.events.map(\.id) == ["2", "5"])
        rig.hub.showAuthor(channelId: x.channelId)
        rig.time.advance(ms: 10_000)
        #expect(rig.hub.display.value.events.map(\.id) == ["2", "5", "6"])
        #expect(rig.delivered.count == 6)
        rig.hub.hideAuthor(x)
        rig.hub.start(liveChatId: "別の配信")
        #expect(rig.hub.hidden.value.isEmpty)
    }

    @Test func 追放より前の投稿は隠し_時間切れや解除の後の投稿は見せる() {
        let banned = ChatEvent.userBanned(.init(id: "b", publishedAtMs: startEpochMs + 100, bannedChannelId: "UC-x", durationSec: 60))
        let rig = HubRig(stream: [
            .pages([page(text("1", by: "x"), banned, text("late", by: "x", atMs: startEpochMs + 50))], holdMs: 10_000),
            .pages([page(text("back", by: "x", atMs: startEpochMs + 70_000))], holdMs: 10_000),
        ])
        rig.hub.start(liveChatId: "chat")
        rig.hub.removeAuthorLocally(channelId: "UC-x")
        rig.time.advance(ms: 20_000)
        #expect(rig.hub.display.value.events.map(\.id) == ["back"])
    }

    @Test func 追放の知らせが手元の削除より先に届いても_解除の後の投稿は見せる() {
        let banned = ChatEvent.userBanned(.init(id: "b", publishedAtMs: startEpochMs + 100, bannedChannelId: "UC-x", durationSec: 60))
        let rig = HubRig(stream: [
            .pages([page(text("1", by: "x"), banned)], holdMs: 10_000),
            .pages([page(text("back", by: "x", atMs: startEpochMs + 70_000))], holdMs: 10_000),
        ])
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 500)
        rig.hub.removeAuthorLocally(channelId: "UC-x")
        rig.time.advance(ms: 20_000)
        #expect(rig.hub.display.value.events.map(\.id) == ["back"])
    }

    @Test func 回線断は間隔を延ばしながら続け_3回失敗したらlistに替え_しばらくしてstreamに戻る() {
        let fail = Self.fail(.transient)
        let rig = HubRig(
            stream: [fail, fail, fail],
            streamRest: .pages([page(text("s"))], holdMs: 10_000),
            pollRest: .pages([page(text("p"), polling: 5_000)])
        )
        rig.hub.start(liveChatId: "chat")
        rig.time.runCurrent()
        #expect(rig.connection == .retrying)
        rig.time.advance(ms: 20_000)
        #expect(rig.stream.openedAt.gaps == [1_000, 2_000])
        #expect(rig.connection == .live)
        #expect(rig.hub.state.value.sourceKind == .poll)
        rig.time.advance(ms: 6 * 60_000)
        #expect(rig.hub.state.value.sourceKind == .stream)
        #expect(rig.delivered.map(\.id) == ["p", "s"])
    }

    @Test func 長い圏外でもあきらめず_戻れば続きから読む() {
        let fails = [ScriptedChatSource.Step](repeating: Self.fail(.transient), count: 40)
        let rig = HubRig(
            stream: [.pages([page(text("1"), token: "A")], holdMs: 10_000)] + fails,
            poll: fails,
            streamRest: .pages([page(text("2"), token: "B")], holdMs: 10_000),
            pollRest: .pages([page(text("2"), token: "B")])
        )
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 12 * 60_000)
        #expect(rig.connection == .retrying)
        rig.time.advance(ms: 30 * 60_000)
        #expect(rig.connection == .live)
        #expect(Set(rig.stream.tokens[1..<41]) == ["A"])
        #expect(rig.poll.tokens.first == "A")
        #expect(rig.delivered.map(\.id) == ["1", "2"])
    }

    @Test func listは返された間隔より速く読まない() {
        let rig = HubRig(stream: [Self.fail(.unsupported)], pollRest: .pages([page(polling: 9_000)]))
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 60_000)
        #expect(rig.poll.openedAt.count >= 5)
        #expect(rig.poll.openedAt.gaps.allSatisfy { $0 >= 9_000 })
    }

    @Test func listが1回で読み切れない量なら_節約より取りこぼさないことを優先する() {
        let full = ChatPage(events: (0..<1_800).map { text("t\($0)") }, nextPageToken: "x", pollingIntervalMs: 2_000)
        let rig = HubRig(stream: [Self.fail(.unsupported)], pollRest: .pages([full]))
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 10_000)
        #expect(Set(rig.poll.openedAt.gaps) == [2_000])
    }

    @Test func どちらの取得口も使えないと言われても止まらず_間を空けて試し続ける() {
        let rig = HubRig(streamRest: Self.fail(.unsupported), pollRest: Self.fail(.unsupported))
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 60_000)
        #expect(rig.connection == .retrying)
        #expect((4...30).contains(rig.ledger.calls.count))
    }

    @Test func 速すぎると言われたら間隔を延ばし_待ち時間の指定に従う() {
        let rig = HubRig(stream: [Self.fail(.rateLimited), Self.fail(.rateLimited, retryAfterMs: 42_000)])
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 60_000)
        #expect(rig.stream.openedAt.gaps == [5_000, 42_000])
    }

    @Test func 認可切れは1回だけ開き直し_だめなら止める() {
        let denied = Self.fail(.unauthorized)
        let once = HubRig(stream: [denied, .pages([page(text("1"))], holdMs: 60_000)])
        once.hub.start(liveChatId: "chat")
        once.time.runCurrent()
        #expect(once.connection == .live)

        let twice = HubRig(stream: [denied, denied, .pages([page(text("1"))], holdMs: 60_000)])
        twice.hub.start(liveChatId: "chat")
        twice.time.advance(ms: 60_000)
        #expect(twice.connection == .authRequired)
        #expect(twice.stream.openedAt.count == 2)
        // ログインし直したら、同じ配信のまま再開できる。
        twice.hub.start(liveChatId: "chat")
        twice.time.advance(ms: 1_000)
        #expect(twice.connection == .live)
    }

    @Test func streamの権限エラーはlistで確かめてから止める() {
        let denied = Self.fail(.forbidden)
        let works = HubRig(stream: [denied], pollRest: .pages([page(text("1"), polling: 5_000)]))
        works.hub.start(liveChatId: "chat")
        works.time.advance(ms: 10 * 60_000)
        #expect(works.connection == .live)
        #expect(works.stream.openedAt.count == 1)

        let both = HubRig(stream: [denied], poll: [denied])
        both.hub.start(liveChatId: "chat")
        both.time.advance(ms: 1_000)
        #expect(both.connection == .authRequired)
    }

    @Test func 続きの位置が無効なら先頭から開き直す() {
        let rig = HubRig(stream: [
            .pages([page(text("1"), token: "old")], holdMs: 10_000),
            Self.fail(.pageTokenInvalid),
            .pages([page(text("1"), text("2"))], holdMs: 60_000),
        ])
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 11_000)
        #expect(rig.stream.tokens == [nil, "old", nil])
        #expect(rig.delivered.map(\.id) == ["1", "2"])
    }

    @Test func 開くたびに続きの位置が無効になっても_割り当てを一気に使わない() {
        let rig = HubRig(streamRest: Self.fail(.pageTokenInvalid, after: [page(text("1"))]))
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 60_000)
        #expect(rig.stream.openedAt.count <= 12)
    }

    @Test func 配信が終わったら止める() {
        let rig = HubRig(stream: [.pages([page(text("1"))], holdMs: 10_000), Self.fail(.chatEnded)])
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 60_000)
        #expect(rig.connection == .ended)
        #expect(rig.stream.openedAt.count == 2)
        #expect(rig.hub.display.value.events.count == 1, "最後の表示は残す")
    }

    @Test func 使い切ったら止めて知らせ_日付が変わったら続きから読む() {
        let rig = HubRig(stream: [
            .pages([page(text("1"), token: "A")], holdMs: 10_000),
            Self.fail(.quotaExceeded),
            .pages([page(text("2"))], holdMs: 60_000),
        ])
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 15_000)
        #expect(rig.connection == .quotaExhausted)
        #expect(rig.hub.state.value.quotaRemaining == 0)
        rig.time.advance(ms: 19 * 3_600_000)
        #expect(rig.stream.openedAt.count == 2)
        rig.time.advance(ms: 3_600_000 + 60_000)
        #expect(rig.connection == .live)
        #expect(rig.stream.tokens[2] == "A")
        #expect(rig.delivered.map(\.id) == ["1", "2"])
    }

    @Test func 使うほど間隔が延び_追放と終了の分を残して止まる() {
        let rig = HubRig(streamRest: .pages([page(text("a"))], holdMs: 10_000), resetsInMs: 40 * 3_600_000)
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 2 * 3_600_000)
        #expect(rig.stream.openedAt.gaps.first == 10_000)
        #expect((11_000...13_000).contains(rig.stream.openedAt.gaps.last ?? 0), "2時間では、まだほとんど休まない")
        rig.time.advance(ms: 8 * 3_600_000)
        #expect((60_000...100_000).contains(rig.stream.openedAt.gaps.last ?? 0))
        rig.time.advance(ms: 13 * 3_600_000)
        #expect(rig.connection == .live, "23時間は保つ")
        #expect(rig.stream.openedAt.gaps.last ?? .max <= 15 * 60_000)
        rig.time.advance(ms: 10 * 3_600_000)
        #expect(rig.connection == .quotaExhausted)
        #expect((200...225).contains(rig.ledger.remaining()))
    }

    @Test func 節約が要るようになったら_静かなあいだだけ長く休み_余っていれば休まない() {
        let rig = HubRig(streamRest: .pages([page()], holdMs: 10_000), left: 6_220)
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 10 * 60_000)
        #expect((11_900...12_200).contains(rig.stream.openedAt.gaps.first ?? 0), "はじめは、残りから決まる間隔だけ")
        #expect((21_900...22_500).contains(rig.stream.openedAt.gaps.last ?? 0), "静かなら10秒まで足す")

        let fresh = HubRig(streamRest: .pages([page()], holdMs: 10_000))
        fresh.hub.start(liveChatId: "chat")
        fresh.time.advance(ms: 10 * 60_000)
        #expect(Set(fresh.stream.openedAt.gaps) == [10_000], "余っているあいだは、静かでも休まない")
    }

    @Test func 同じ配信でstartを重ねても1本_別の配信なら0から() {
        let rig = HubRig(stream: [.pages([page(text("1"), text("1"))], holdMs: 60_000), .pages([page(text("9"))], holdMs: 60_000)])
        rig.hub.start(liveChatId: "chat")
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 1_000)
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 1_000)
        #expect(rig.stream.openedAt.count == 1)
        #expect(rig.hub.state.value.duplicates == 1)
        rig.hub.pin(eventId: "1")
        rig.hub.start(liveChatId: "other")
        rig.time.advance(ms: 1_000)
        #expect(rig.hub.state.value.received == 1)
        #expect(rig.hub.state.value.duplicates == 0)
        #expect(rig.hub.pinned.value == nil)
        #expect(rig.hub.display.value.events.map(\.id) == ["9"])
        #expect(rig.stream.tokens == [nil, nil])
        #expect(rig.delivered.map(\.id) == ["1", "9"])
    }

    @Test func 止めても表示と固定は残り_同じ配信で再開したら二度渡さない() {
        let rig = HubRig(stream: [
            .pages([page(text("1"), superChat("2"), token: "A")], holdMs: 60_000),
            .pages([page(superChat("2"), text("3"))], holdMs: 60_000),
        ])
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 1_000)
        rig.hub.pin(eventId: "1")
        rig.hub.stop()
        rig.time.advance(ms: 10_000)
        #expect(rig.connection == .stopped)
        #expect(rig.stream.openedAt.count == 1)
        #expect(rig.hub.display.value.events.count == 2)
        #expect(rig.hub.pinned.value?.id == "1")
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 1_000)
        #expect(rig.stream.tokens == [nil, "A"])
        #expect(rig.delivered.map(\.id) == ["1", "2", "3"])
    }

    /// アプリが落ちたあとの続き。取得口は、前に届いた分を初めから渡し直す。
    @Test func 前の回の投げ銭は一覧に戻り_届き直しても渡さず_消された分は戻さない() {
        func gift(_ count: Int) -> ChatEvent {
            .gift(.init(id: "g", publishedAtMs: startEpochMs, author: author("b"), name: "花", jewels: 10, comboCount: count))
        }
        let rig = HubRig(stream: [Self.fail(.transient), .pages(
            [page(superChat("1"), superChat("消えた"), gift(1), gift(2), gift(3), superChat("2"), text("t"))], holdMs: 60_000
        )])
        rig.hub.start(liveChatId: "chat", earlier: EarlierSupport(events: [superChat("1"), superChat("消えた"), gift(2)], removedIds: ["消えた"]))
        rig.time.advance(ms: 250)
        #expect(rig.hub.display.value.events.map(\.id) == ["1", "g"], "つながる前から見える")
        #expect(rig.hub.state.value.received == 0)
        rig.time.advance(ms: 30_000)
        #expect(rig.delivered == [gift(3), superChat("2"), text("t")], "増えた連打だけが新しい")
        #expect(rig.hub.state.value.receivedSupport == 2)
        #expect(!rig.hub.display.value.events.contains { $0.id == "消えた" })
    }

    @Test func 止めてすぐ始めても_取得は1本だけ() {
        let rig = HubRig(streamRest: .pages([page(text("1"))], holdMs: 60_000))
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 1_000)
        for _ in 0..<5 {
            rig.hub.stop()
            rig.hub.start(liveChatId: "chat")
        }
        rig.time.advance(ms: 1_000)
        #expect(rig.stream.openedAt.count == 2)
        #expect(rig.connection == .live)
    }

    @Test func 取得口の思わぬ失敗でも止まらない() {
        let rig = HubRig(stream: [.crash, .pages([page(text("1"))], holdMs: 60_000)])
        rig.hub.start(liveChatId: "chat")
        rig.time.advance(ms: 5_000)
        #expect(rig.connection == .live)
    }

    @Test func 受け手がやめたら外れる_窓口を手放したら取得も止まる() {
        let time = VirtualTime()
        let source = ScriptedChatSource(.stream, time: time, script: [], rest: .pages([page(text("1"))], holdMs: 1_000))
        let poll = ScriptedChatSource(.poll, time: time, script: [])
        var hub: DefaultChatHub? = DefaultChatHub(
            clock: time, quota: FakeQuotaLedger(time: time), stream: source, poll: poll, config: ChatHubConfig(),
            pacer: QuotaPacer(), jitter: { _ in 0 }, executor: time
        )
        let ended = Counter()
        if let batches = hub?.batches(subscriber: "gone") {
            let reader = time.launch {
                for await _ in batches {}
                ended.add()
            }
            time.runCurrent()
            reader.cancel()
            time.runCurrent()
        }
        #expect(ended.count == 1)
        hub?.start(liveChatId: "chat")
        time.advance(ms: 100)
        weak let released = hub
        hub = nil
        #expect(released == nil)
        time.advance(ms: 60 * 60_000)
        #expect(source.openedAt.count == 1)
    }
}

/// 閉じた中から数える。
final class Counter: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func add() { value.withLock { $0 += 1 } }
}

final class Box<Value>: Sendable {
    let value: Mutex<Value>
    init(_ value: sending Value) { self.value = Mutex(value) }
}
