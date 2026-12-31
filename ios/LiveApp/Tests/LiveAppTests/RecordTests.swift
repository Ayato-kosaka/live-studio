import Foundation
import LiveCore
import LiveCoreTesting
import Testing
@testable import LiveStore
@testable import LiveApp

/// 配信の記録が、落ちても戻り、期限とログアウトで消えること。
struct RecordTests {
    private static let dayMs: Int64 = 24 * 60 * 60_000

    private func superChat(_ app: TestApp, _ id: String, yen: Int64 = 500) -> ChatEvent {
        .superChat(ChatEvent.SuperChat(
            id: id, publishedAtMs: app.time.epochMs(), author: ChatAuthor(channelId: "c\(id)", displayName: "視聴者\(id)"),
            amount: ChatAmount(micros: yen * 1_000_000, currency: "JPY", display: "￥\(yen)"), tier: 2, text: "応援"
        ))
    }

    private func shown(_ app: TestApp) -> String? { app.engine.told.withLock { $0.overlay.alert?.event.id } }

    /// 同じ置き場所で、次に起動したアプリ。YouTube の側では、枠が続いている。
    private func next(after app: TestApp) -> TestApp {
        app.crash()
        let next = TestApp(signIn: true, time: app.time, directory: app.directory, logs: app.parts.fakeLogs)
        for broadcast in app.api.broadcasts { next.api.put(broadcast) }
        next.changeScene { try $0.addingLayer(NewLayers.alert(.portrait)) }
        return next
    }

    @Test func supportComesBackAfterACrashAndDoesNotRingTwice() throws {
        let first = TestApp(signIn: true)
        first.changeScene { try $0.addingLayer(NewLayers.alert(.portrait)) }
        first.liveWithAccount()
        first.time.advance(ms: 20_000)
        first.chat.receive(superChat(first, "1"), superChat(first, "2", yen: 1_000))
        first.time.runCurrent()
        #expect(shown(first) == "1")
        first.time.advance(ms: 2_000)

        // 1件目を鳴らしている途中で落ちた。
        let second = next(after: first)
        let interrupted = try #require(try second.ask { await $0.interrupted() })
        second.tell { await $0.keepInterrupted(interrupted) }
        second.tell { await $0.openPreview() }
        second.tell { await $0.start(.resume(broadcastId: "broadcast-1")) }
        #expect(second.status.stage == .live)
        #expect(second.status.support.money == [MoneyTotal(currency: "JPY", micros: 1_500_000_000, count: 2)], "合計が戻る")
        #expect(second.chat.earlier.withLock { $0.events.map(\.id) } == ["1", "2"], "一覧に戻す分が、窓口に渡る")
        for _ in 0..<40 {
            #expect(shown(second) != "1", "鳴らし始めたものは、もう鳴らさない")
            second.time.advance(ms: 500)
        }

        // つなぎ直した窓口が、同じ投げ銭をもう一度渡しても、数えない・鳴らさない。
        second.chat.receive(superChat(second, "1"))
        second.time.advance(ms: 1_000)
        #expect(second.status.support.money.first?.count == 2)
    }

    /// 閉じたあとの、データベースの1列目。
    private func rows(_ app: TestApp, _ sql: String) throws -> [String] {
        try Database(app.directory.appendingPathComponent("history.db")).query(sql) { $0[0].text ?? $0[0].int.map(String.init) ?? "" }
    }

    /// 小窓・補正・投げ銭が、記録・熱の制御に通しでつながっている。
    @Test func whatWasOnAndHowHotItGotIsInTheDatabase() throws {
        let app = TestApp(signIn: true)
        let look = try EffectSettings(smoothing: 0.5)
        app.change { $0.effects = look }
        app.changeScene { try $0.withPip(true).addingLayer(NewLayers.alert(.portrait)) }
        app.liveWithAccount()
        app.time.advance(ms: 2_000)
        app.chat.receive(superChat(app, "1"))
        app.time.advance(ms: 60_000)
        app.device.change { $0.thermal = .critical }
        app.time.advance(ms: 60_000)
        let hot = try #require(app.status.quality)
        #expect(hot.thermalLevel == .critical && hot.beauty == .off && !hot.thermalLevel.allows(.secondCamera))
        #expect(app.engine.told.withLock { $0.quality } == hot, "映像の側が、補正と小窓を止める材料")
        app.tell { await $0.end(completeBroadcast: true) }
        app.crash()

        let on = try rows(app, "SELECT detail FROM session_event WHERE kind = 'FEATURE_ON'")
        #expect(Set(on).isSuperset(of: ["BEAUTY", "DUAL_CAMERA"]), "\(on)")
        #expect(try !rows(app, "SELECT detail FROM session_event WHERE kind = 'QUALITY_CHANGED'").isEmpty)
        let levels = try rows(app, "SELECT thermal_level FROM session_minute ORDER BY minute_index")
        #expect(levels.first == "NORMAL" && levels.last == "CRITICAL")
        #expect(try rows(app, "SELECT alerted FROM support_event") == ["1"])
        #expect(try rows(app, "SELECT SUM(amount_micros) FROM support_event") == ["500000000"])
        // 熱で止めたことは、利用者が選んだものを変えない。
        #expect(app.settings.value.effects == look && app.scenes.value.active?.pip != nil)
    }

    @Test func whatWasStoppedFromAfarIsNeitherShownNorRecorded() throws {
        let app = TestApp(signIn: true, remoteJson: #"{"version":1,"revision":"r1","disable":[{"feature":"BEAUTY"},{"feature":"DUAL_CAMERA"}]}"#)
        let look = try EffectSettings(smoothing: 0.5)
        app.change { $0.effects = look }
        app.changeScene { try $0.withPip(true) }
        app.liveWithAccount()
        // つまみを動かしている途中の見た目も、止めたままにする。
        app.tell { await $0.showEffects(look) }
        app.time.advance(ms: 2_000)
        #expect(app.engine.told.withLock { $0.effects } == EffectSettings())
        #expect(app.engine.told.withLock { $0.scene?.pip } == nil)
        app.tell { await $0.end(completeBroadcast: true) }
        app.crash()
        let on = try rows(app, "SELECT detail FROM session_event WHERE kind = 'FEATURE_ON'")
        #expect(!on.contains("BEAUTY") && !on.contains("DUAL_CAMERA"), "\(on)")
        #expect(app.settings.value.effects == look && app.scenes.value.active?.pip != nil)
    }

    /// 開始の直前からの分だけを鳴らす。長く落ちていたあとに、昔の通知をまとめて鳴らさない。
    @Test func whatWaitedForItsTurnRingsOnlyWhenRecent() throws {
        func resume(afterMs: Int64) throws -> TestApp {
            let first = TestApp(signIn: true)
            first.changeScene { try $0.addingLayer(NewLayers.alert(.portrait)) }
            first.liveWithAccount()
            first.chat.receive(superChat(first, "1"), superChat(first, "2"))
            first.time.advance(ms: 2_000)
            first.time.advance(ms: afterMs)
            let second = next(after: first)
            second.tell { await $0.openPreview() }
            second.tell { await $0.start(.resume(broadcastId: "broadcast-1")) }
            return second
        }
        #expect(try shown(resume(afterMs: 1_000)) == "2")
        let late = TestApp(signIn: true)
        late.liveWithAccount()
        late.chat.receive(superChat(late, "2"))
        late.time.advance(ms: 1_000)
        late.crash()
        late.time.advance(ms: 60_000)
        let second = next(after: late)
        second.tell { await $0.openPreview() }
        second.tell { await $0.start(.resume(broadcastId: "broadcast-1")) }
        #expect(shown(second) == nil)
        #expect(second.status.support.money.first?.count == 1)
    }

    /// 落ちて失うのは、最大1秒ぶんまで。
    @Test func supportIsWrittenWithinASecond() throws {
        let app = TestApp(signIn: true)
        app.liveWithAccount()
        app.time.advance(ms: 5_300)
        app.chat.receive(superChat(app, "1"))
        app.time.advance(ms: 100)
        app.chat.receive(superChat(app, "2"))
        app.time.advance(ms: 1_000)
        let other = try app.time.run { [history = next(after: app).history] in await history.ledger(sessionId: "next", broadcastId: "broadcast-1") }
        #expect(other.list.map(\.id) == ["1", "2"])
    }

    @Test func aFullDeviceDoesNotStopTheStreamAndIsToldOnce() throws {
        let app = TestApp(signIn: true)
        app.changeScene { try $0.addingLayer(NewLayers.alert(.portrait)) }
        app.liveWithAccount()
        #expect(!app.status.notRecorded)
        app.crash()
        app.chat.receive(superChat(app, "1"))
        app.time.advance(ms: 2_000)
        #expect(app.status.stage == .live)
        #expect(app.status.notRecorded)
        #expect(shown(app) == "1", "書けなくても鳴らす")
        #expect(app.status.support.money.first?.count == 1)
        app.tell { await $0.end(completeBroadcast: true) }
        #expect(app.status.stage == .preparing)
        let recap = try #require(app.history.recaps.value.first, "書けなくても、まとめは見せる")
        #expect(recap.title == "朝の散歩" && recap.id == app.status.finishedRecapId)
        #expect(!app.status.notRecorded)
    }

    @Test func whatYouTubeGaveIsForgottenAfter28Days() throws {
        let app = TestApp(signIn: true)
        app.liveWithAccount()
        app.chat.receive(superChat(app, "1"))
        app.time.advance(ms: 61_000)
        app.tell { await $0.end(completeBroadcast: true) }
        app.time.advance(ms: 28 * Self.dayMs - 90_000)
        app.tell { await $0.forgetExpired() }
        let kept = try #require(app.history.recaps.value.first)
        #expect(kept.insights != nil && kept.title == "朝の散歩" && kept.watchUrl != nil)
        app.time.advance(ms: 180_000)
        #expect(kept.shown(atEpochMs: app.time.epochMs()).watchUrl == nil, "消し終わる前でも見せない")
        app.tell { await $0.forgetExpired() }
        let left = try #require(app.history.recaps.value.first)
        #expect(left.insights == nil && left.watchUrl == nil && left.summary.chatReceived == 0)
        #expect(left.title == "朝の散歩", "このアプリで入れた題は、YouTube から受け取ったものではない")
        #expect(left.summary.averageKbps == kept.summary.averageKbps)
        #expect(app.parts.fakeLogs.forgottenBefore.withLock { $0 } == app.time.epochMs() - 28 * Self.dayMs)
    }

    @Test func signingOutWhileLiveForgetsThisStreamToo() throws {
        let app = TestApp(signIn: true)
        app.liveWithAccount()
        app.chat.receive(superChat(app, "1"))
        app.time.advance(ms: 61_000)
        app.tell { await $0.forgetAccount() }
        let started = try #require(app.parts.fakeLogs.all.first).header.startedAtEpochMs
        #expect(app.parts.fakeLogs.forgottenBefore.withLock { $0 } == started, "書いている途中の回の計測には触らない")
        #expect(app.status.stage == .live)
        app.chat.receive(superChat(app, "2"))
        app.time.advance(ms: 61_000)
        app.tell { await $0.end(completeBroadcast: true) }
        let recap = try #require(app.history.recaps.value.first)
        #expect(recap.insights == nil && recap.watchUrl == nil)
        #expect(recap.summary.averageKbps == 6_100, "計測は残る")
        let ledger = try app.time.run { [history = app.history] in await history.ledger(sessionId: "x", broadcastId: "broadcast-1") }
        #expect(ledger.list.isEmpty)
    }

    /// 枠の記録が消えていれば、どの枠に続けるか分からない。
    @Test func doesNotOfferToContinueWhenTheBroadcastWasForgotten() throws {
        let first = TestApp(signIn: true)
        first.liveWithAccount()
        first.time.advance(ms: 5_000)
        let second = next(after: first)
        second.tell { await $0.forgetAccount() }
        #expect(try second.ask { await $0.interrupted() } == nil)
        #expect(second.history.recaps.value.count == 1)
    }

    @Test func theFirstSceneIsOnlyTheCamera() async {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("liveapp-\(UUID().uuidString)")
        func store() -> StudioSceneStore {
            StudioSceneStore(studio: Studio(directory: place, assets: place, vault: MemoryVault(), nowMs: 0), clock: SystemLiveClock())
        }
        #expect(await store().load() == StudioSceneStore.initial)
        #expect(StudioSceneStore.initial.active?.layers.map(\.id) == ["camera"])
    }
}

@MainActor
struct DataDeletionTests {
    /// 秘密も、場面も、記録も、置き場ごと残らない。
    @Test func deletingEverythingLeavesNothing() async throws {
        let app = await ModelApp(signIn: true)
        app.login.source.send(.signedIn)
        #expect(await app.model.saveStreamKey("abcd-efgh-1234"))
        await app.model.services.settings.save { $0.title = "題" }
        #expect(FileManager.default.fileExists(atPath: app.directory.appendingPathComponent("history.db").path))
        #expect(await app.model.deleteEverything())
        #expect(!FileManager.default.fileExists(atPath: app.directory.path))
        #expect(app.vault.isEmpty)
        #expect(app.login.state.value == .signedOut)
    }

    @Test func nothingIsDeletedWhileLive() async throws {
        let app = await ModelApp()
        #expect(await app.model.saveStreamKey("abcd-efgh-1234"))
        app.model.openPreview()
        #expect(app.model.start())
        await app.until("始まらない") { app.model.status.stage == .live }
        #expect(await !app.model.deleteEverything())
        #expect(!app.vault.isEmpty)
        app.model.end(completeBroadcast: true)
        await app.until("終わらない") { app.model.status.stage == .preparing }
        await app.end()
    }
}
