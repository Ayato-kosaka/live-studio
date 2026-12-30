import Foundation
import LiveCore
import LiveCoreTesting
import LiveMediaCore
import LiveStream
import Testing
@testable import LiveApp

/// 枠の設定・広告・遅延・移り変わり。失敗しても配信が続くことを見る。
struct StudioTests {
    @Test func aRefusedSettingDoesNotStopTheStream() throws {
        let app = TestApp(signIn: true)
        let studio = try #require(app.parts.fakeStudio)
        studio.state.withLock { $0.refused = ["playback"] }
        let assets = app.assets
        let added = try app.ask { _ in await assets.add(data: Data([1, 2, 3, 4]), name: "表紙", kind: .image, fileExtension: "jpg") }
        let asset = try #require(added)
        app.change {
            $0.setup = try! BroadcastSetup(description: "説明", categoryId: "19", latency: .low, dvr: false)
            $0.thumbnailAssetId = asset.id
        }
        app.liveWithAccount()
        #expect(app.status.stage == .live)
        #expect(app.status.setupProblems == [.playback])
        #expect(Set(studio.applied) == ["details", "thumbnail"])
        app.tell { await $0.dismissSetupProblems() }
        #expect(app.status.setupProblems.isEmpty)
    }

    @Test func theUsualSettingsAskNothing() throws {
        let app = TestApp(signIn: true)
        app.liveWithAccount()
        #expect(try #require(app.parts.fakeStudio).applied.isEmpty)
    }

    @Test func aMissingThumbnailIsReported() {
        let app = TestApp(signIn: true)
        app.change { $0.thumbnailAssetId = "gone" }
        app.liveWithAccount()
        #expect(app.status.stage == .live)
        #expect(app.status.setupProblems == [.thumbnail])
    }

    @Test func adsAppearOnlyWhenTheChannelHasThem() throws {
        let without = TestApp(signIn: true)
        without.liveWithAccount()
        without.time.advance(ms: 20_000)
        #expect(without.status.ads == nil)
        #expect(try !without.ask { await $0.insertAd() })

        let app = TestApp(signIn: true)
        let studio = try #require(app.parts.fakeStudio)
        studio.state.withLock { $0.ads = AdStatus(on: true, schedule: .off) }
        app.liveWithAccount()
        app.time.advance(ms: 20_000)
        #expect(app.status.ads?.schedule == .off)
        #expect(try app.ask { await $0.insertAd() })
        #expect(try app.ask { await $0.setAds(.every(seconds: 600)) })
        #expect(app.status.ads?.schedule == .every(seconds: 600))
        studio.state.withLock { $0.refused = ["ad"] }
        #expect(try !app.ask { await $0.insertAd() })
        #expect(app.status.stage == .live)
    }

    @Test func theRecapKeepsHowTheStreamWent() throws {
        let app = TestApp(signIn: true)
        try #require(app.parts.fakeStudio).state.withLock { $0.statistics = LiveStatistics(viewers: 12, likes: 3) }
        app.liveWithAccount()
        let at = app.time.epochMs()
        app.chat.receive(.text(ChatEvent.Text(id: "1", publishedAtMs: at, author: ChatAuthor(channelId: "c", displayName: "人"), text: "a")))
        app.time.advance(ms: 125_000)
        #expect(app.status.viewers == 12)
        app.tell { await $0.end(completeBroadcast: true) }
        let insights = try #require(app.history.recaps.value.first?.insights)
        #expect(insights.likes == 3)
        #expect(insights.viewers.map(\.value) == [12, 12])
        #expect(insights.chat.map(\.value) == [1])
    }

    /// 遅らせた30秒の後ではなく、始める前に分かる。
    @Test func aWrongKeyIsToldBeforeADelayedStreamStarts() throws {
        let app = TestApp()
        app.change { $0.delaySec = 30 }
        app.parts.next.withLock { $0.publishFailure = .rejected }
        app.liveWithKey()
        #expect(app.status.stage == .preparing)
        #expect(app.status.startFailure == .rejected)
    }

    @Test func aDelayedStreamGoesOnAtOnceAndDrainsAtTheEnd() throws {
        let app = TestApp()
        app.change { $0.delaySec = 30 }
        app.liveWithKey()
        #expect(app.status.stage == .live)
        #expect(app.status.publish == .delayed)
        #expect(app.publisher.told.withLock { $0.delayMs } == 30_000)
        let quality = app.status.quality
        app.time.advance(ms: 25_000)
        #expect(app.status.quality == quality, "溜めているあいだに、画質を下げない")
        app.publisher.connected(reconnects: 0)
        app.time.advance(ms: 10_000)
        app.tell { await $0.end(completeBroadcast: true, sendingRest: true) }
        #expect(app.publisher.told.withLock { $0.drained } == 1)
        #expect(app.history.recaps.value.first?.summary.disconnectedMs == 0)

        app.change { $0.delaySec = 0 }
        app.liveWithKey()
        #expect(app.publisher.told.withLock { $0.delayMs } == 0)
        app.tell { await $0.end(completeBroadcast: true, sendingRest: true) }
        #expect(app.publisher.told.withLock { $0.drained } == 0)
    }

    @Test func reservingKeepsTheSettingsAndTellsWhatFailed() throws {
        let app = TestApp(signIn: true)
        try #require(app.parts.fakeStudio).state.withLock { $0.refused = ["details"] }
        app.change { $0.setup = try! BroadcastSetup(categoryId: "19") }
        let made = try app.ask { try? await $0.reserve(title: "予約", privacy: .private, madeForKids: false, atEpochMs: 1) }
        let (broadcast, problems) = try #require(made)
        #expect(broadcast.title == "予約")
        #expect(problems == [.details])
        #expect(app.status.stage == .preparing)
    }
}
