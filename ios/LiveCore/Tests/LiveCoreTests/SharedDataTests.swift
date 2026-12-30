import LiveCore
import LiveCoreTesting
import Testing

/// Android と同じ `testdata/` を流し、同じ結果になることを見る。
@Suite("両 OS 共通の試験データ")
struct SharedDataTests {
    @Test func 自動制御() throws {
        for sample in try ControlCase.all() {
            #expect(try sample.run { DefaultQualityController(config: $0) } == [])
        }
    }

    @Test func 自動制御の変わり目が1つ残らず同じ() throws {
        for sample in try ControlTrace.all() {
            let changes = sample.changes { DefaultQualityController(config: $0) }
            #expect(changes.count == sample.changes.count, "\(sample.name)")
            for (actual, expected) in zip(changes, sample.changes) where actual != expected {
                Issue.record("\(sample.name): \(expected) のはずが \(actual)")
                break
            }
        }
    }

    @Test func 開始時の提案() throws {
        for sample in try ProfileCase.all() { #expect(try sample.run(DefaultPersonalizer()) == []) }
    }

    @Test func 配信のまとめ() throws {
        for sample in try MetricsCase.all() { #expect(try sample.run() == []) }
    }

    @Test func 配信の移り変わり() throws {
        for sample in try InsightsCase.all() { #expect(try sample.run() == []) }
    }

    @Test func 遠隔の設定() throws {
        for sample in try RemoteCase.all() { #expect(try sample.run() == []) }
    }

    @Test func コメントの応答() throws {
        for sample in try ChatApiCase.all() {
            let read = try sample.read()
            #expect(read.events.count == sample.expect.events.count, "\(sample.name)")
            #expect(read == sample.expect, "\(sample.name)")
        }
    }

    @Test func コメントの窓口() throws {
        for sample in try ChatHubCase.all() {
            let rig = HubRig(stream: sample.opens.enumerated().map { i, events in
                .pages([ChatPage(events: events, nextPageToken: "t\(i)")], holdMs: 10_000)
            })
            rig.hub.start(liveChatId: "chat")
            for open in sample.opens.indices {
                rig.time.advance(ms: 1_000)
                if let pin = sample.pinAfterOpen, pin.open == open { #expect(rig.hub.pin(eventId: pin.eventId), "\(sample.name)") }
                rig.time.advance(ms: 9_000)
            }
            rig.time.advance(ms: 1_000)
            let state = rig.hub.state.value
            #expect(rig.delivered.map(\.dedupeKey) == sample.expect.delivered, "\(sample.name)")
            #expect(state.received == sample.expect.received, "\(sample.name)")
            #expect(state.receivedSupport == sample.expect.receivedSupport, "\(sample.name)")
            #expect(state.duplicates == sample.expect.duplicates, "\(sample.name)")
            #expect(rig.hub.pinned.value?.id == sample.expect.pinnedId, "\(sample.name)")
            let shown = Set(rig.hub.display.value.events.map(\.id))
            #expect(shown.isDisjoint(with: sample.expect.notDisplayed ?? []), "\(sample.name)")
        }
    }
}
