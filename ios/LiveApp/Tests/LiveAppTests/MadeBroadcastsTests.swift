import Foundation
import LiveCore
import LiveStore
import LiveStream
import Testing
@testable import LiveApp

/// 始める・予約する途中でやめても、チャンネルに空の配信枠を残さない。
@Suite struct MadeBroadcastsTests {
    private func left(_ app: TestApp) -> [String] { app.api.broadcasts.map(\.id).sorted() }

    /// 枠はできたが、映像がつながらないところでやめる。
    private func cancelHalfway(_ app: TestApp) {
        app.parts.next.withLock { $0.neverConnect = true }
        app.liveWithAccount()
        #expect(app.status.stage == .starting)
        app.tell { await $0.cancelStart() }
        #expect(app.status.stage == .preparing)
        app.parts.next.withLock { $0.neverConnect = false }
    }

    @Test func theBroadcastMadeForACancelledStartIsRemoved() {
        let app = TestApp(signIn: true)
        cancelHalfway(app)
        #expect(left(app).isEmpty)
    }

    @Test func aStartCancelledBeforeTheAnswerIsAlsoRemoved() {
        let app = TestApp(signIn: true)
        app.api.state.withLock { $0.whileCreating = { [time = app.time] in try? await time.sleep(ms: 3_000) } }
        app.liveWithAccount()
        app.tell { await $0.cancelStart() }
        #expect(app.status.stage == .preparing, "返事を待たずに、準備へ戻る")
        #expect(left(app).count == 1)
        app.time.advance(ms: 3_000)
        #expect(left(app).isEmpty)
    }

    @Test func aRefusedStartIsRemovedButAStartedOneAndAContinuedOneStay() throws {
        let app = TestApp(signIn: true)
        app.parts.next.withLock { $0.publishFailure = .rejected }
        app.liveWithAccount()
        #expect(app.status.startFailure == .rejected)
        #expect(left(app).isEmpty)

        app.liveWithAccount()
        #expect(app.status.stage == .live)
        let id = try #require(left(app).first)
        app.tell { await $0.end(completeBroadcast: false) }
        app.tell { await $0.sweepUnusedBroadcasts() }
        #expect(left(app) == [id])

        app.parts.next.withLock { $0.neverConnect = true }
        app.tell { await $0.start(.resume(broadcastId: id)) }
        #expect(app.status.stage == .starting)
        app.tell { await $0.cancelStart() }
        #expect(left(app) == [id])
    }

    @Test func whatCouldNotBeRemovedGoesTheNextTime() throws {
        let app = TestApp(signIn: true)
        app.parts.fakeStudio?.state.withLock { $0.refused = ["delete"] }
        cancelHalfway(app)
        let empty = try #require(app.api.broadcasts.first)

        // アプリを開き直した。前からある予約には触らない。
        let next = TestApp(signIn: true, directory: app.directory)
        next.api.put(empty)
        next.api.put(Broadcast(id: "reserved", title: "予約", privacy: .public, status: .ready))
        next.tell { await $0.sweepUnusedBroadcasts() }
        #expect(left(next) == ["reserved"])
        next.tell { await $0.sweepUnusedBroadcasts() }
        #expect(next.parts.fakeStudio?.applied.filter { $0.hasPrefix("delete") }.count == 1, "1度消したら、もう頼まない")
    }

    @Test func aLeftoverChosenToStartIsNoLongerRemoved() throws {
        let app = TestApp(signIn: true)
        app.parts.fakeStudio?.state.withLock { $0.refused = ["delete"] }
        cancelHalfway(app)
        let id = try #require(left(app).first)
        app.parts.fakeStudio?.state.withLock { $0.refused = [] }
        app.tell { await $0.start(.resume(broadcastId: id)) }
        app.tell { await $0.sweepUnusedBroadcasts() }
        #expect(left(app) == [id])
    }

    /// 番号の控えを消す前に落ちても、配信中の枠は終えない。
    @Test func aLiveBroadcastSurvivesReopeningTheApp() throws {
        let app = TestApp(signIn: true)
        app.parts.next.withLock { $0.neverConnect = true }
        app.liveWithAccount()
        let id = try #require(left(app).first)
        _ = try app.time.run { [api = app.api] in try await api.goLive(broadcastId: id) }
        let live = try #require(app.api.broadcasts.first)

        let next = TestApp(signIn: true, directory: app.directory)
        next.api.put(live)
        next.tell { await $0.sweepUnusedBroadcasts() }
        #expect(next.api.broadcasts.first?.status == live.status)
    }

    /// 映像が届いて始まっていた枠は消せないので、終える。
    @Test func aBroadcastThatHadStartedIsCompleted() throws {
        let app = TestApp(signIn: true)
        app.parts.next.withLock { $0.neverConnect = true }
        app.liveWithAccount()
        let id = try #require(left(app).first)
        _ = try app.time.run { [api = app.api] in try await api.goLive(broadcastId: id) }
        app.tell { await $0.cancelStart() }
        #expect(app.api.broadcasts.first?.status == .complete)
    }

    @Test func aReservationStaysAndACancelledOneIsRemoved() throws {
        let app = TestApp(signIn: true)
        app.api.state.withLock { $0.whileCreating = { [time = app.time] in try? await time.sleep(ms: 3_000) } }
        let controller = app.controller
        let task = Task(executorPreference: app.time) {
            _ = try await controller.reserve(title: "夜の配信", privacy: .public, madeForKids: false, atEpochMs: 1_800_000_000_000)
        }
        app.time.runCurrent()
        task.cancel()
        app.time.advance(ms: 4_000)
        #expect(left(app).isEmpty)

        app.api.state.withLock { $0.whileCreating = {} }
        let (made, _) = try app.time.run {
            try await controller.reserve(title: "夜の配信", privacy: .public, madeForKids: false, atEpochMs: 1_800_000_000_000)
        }
        app.tell { await $0.sweepUnusedBroadcasts() }
        #expect(left(app) == [made.id])
    }

    @Test func signingOutForgetsTheNumbersToo() {
        let app = TestApp(signIn: true)
        app.parts.fakeStudio?.state.withLock { $0.refused = ["delete"] }
        cancelHalfway(app)
        let file = app.directory.appendingPathComponent("made-broadcasts.json").path
        #expect(FileManager.default.fileExists(atPath: file))
        app.tell { await $0.forgetAccount() }
        #expect(!FileManager.default.fileExists(atPath: file))
    }

    /// 消しに行けなくても（ログインが切れた・通信できない）、番号は28日で忘れる。画面を開かない裏の処理でも同じ。
    @Test func theNumbersExpireEvenWhenTheyCannotBeRemoved() throws {
        let app = TestApp(signIn: true)
        app.parts.fakeStudio?.state.withLock { $0.refused = ["delete"] }
        cancelHalfway(app)
        let id = try #require(left(app).first)
        let file = app.directory.appendingPathComponent("made-broadcasts.json")
        func kept() -> Bool { (try? String(contentsOf: file, encoding: .utf8))?.contains(id) == true }
        app.time.advance(ms: History.keepYouTubeMs - 60_000)
        app.tell { await $0.forgetExpired() }
        #expect(kept())
        app.time.advance(ms: 60_000)
        app.tell { await $0.forgetExpired() }
        #expect(!kept())
    }

    @Test func numbersFromAClockThatWasAheadAreForgotten() async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("liveapp-\(UUID().uuidString)")
        let now = SystemLiveClock().epochMs()
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let file = place.appendingPathComponent("made-broadcasts.json")
        try Data(#"{"made":[{"id":"ahead","atEpochMs":\#(now + 100 * 86_400_000)},{"id":"kept","atEpochMs":\#(now)}]}"#.utf8).write(to: file)
        await LocalStorage.forgetExpired(LiveFiles(place), app: AppInfo(version: "1", build: 1, deviceModel: "見本", osVersion: "1"))
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("ahead") && text.contains("kept"))
        try FileManager.default.removeItem(at: place)
    }

    /// 1日の上限は遠隔の設定で変わる。配信中は変えない。
    @Test func theDailyLimitComesFromTheRemoteSettings() {
        let app = TestApp(remoteJson: #"{"version": 1, "quotaPerDevice": 20000}"#)
        #expect(app.parts.quotaLimit.withLock { $0 } == 20_000)
        app.liveWithKey()
        app.remote.send(RemoteConfig())
        app.time.runCurrent()
        #expect(app.parts.quotaLimit.withLock { $0 } == 20_000)
        app.tell { await $0.end(completeBroadcast: true) }
        #expect(app.parts.quotaLimit.withLock { $0 } == DailyQuotaLedger.defaultDailyLimit)
    }
}
