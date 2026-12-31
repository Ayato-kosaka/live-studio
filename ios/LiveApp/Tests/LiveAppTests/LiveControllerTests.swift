import Foundation
import LiveCore
import LiveCoreTesting
import LiveMediaCore
import LiveStream
import Testing
@testable import LiveApp

/// 配信の進行。部品は仮のもので、つなぎ方と順番だけを見る。場面は Android の `LiveControllerTest` とそろえる。
struct LiveControllerTests {
    @Test func startsAndEndsWithOnlyAStreamKey() throws {
        let app = TestApp()
        app.liveWithKey()
        #expect(app.status.stage == .live)
        #expect(app.publisher.told.withLock { $0.target?.streamKey.value } == "abcd-efgh-1234")
        #expect(app.host.running.value)
        #expect(app.engine.told.withLock { $0.sinks.count } == 1)
        #expect(app.engine.state.value.isRunning)

        app.time.advance(ms: 10_500)
        app.tell { await $0.end(completeBroadcast: true) }
        #expect(app.status.stage == .preparing)
        #expect(!app.host.running.value)
        #expect(app.engine.state.value == .idle)
        #expect(app.engine.told.withLock { $0.sinks.isEmpty })
        let recap = try #require(app.history.recaps.value.first)
        #expect(app.history.recaps.value.count == 1)
        #expect(app.status.finishedRecapId == recap.id)
        #expect(recap.summary.averageKbps == 6_100)
        #expect(try app.ask { await $0.interrupted() } == nil)
        #expect(app.parts.fakeProfileStore.profile.withLock { $0.outcomes.count } == 1)
    }

    @Test func missingKeyReturnsToPreparing() {
        let app = TestApp()
        app.tell { await $0.openPreview() }
        app.tell { await $0.start(.streamKey) }
        #expect(app.status.stage == .preparing)
        #expect(app.status.startFailure == .noStreamKey)
        #expect(!app.host.running.value)
        #expect(app.engine.state.value == .ready)
    }

    @Test func missingPermissionIsReported() {
        let app = TestApp()
        app.device.permitted.withLock { $0 = false }
        app.liveWithKey()
        #expect(app.status.startFailure == .permission)
        #expect(app.parts.publisher == nil)
    }

    @Test func rejectedKeyIsReportedAndEverythingIsReleased() throws {
        let app = TestApp()
        app.parts.next.withLock { $0.publishFailure = .rejected }
        app.liveWithKey()
        #expect(app.status.startFailure == .rejected)
        #expect(app.engine.told.withLock { $0.sinks.isEmpty })
        #expect(app.history.recaps.value.isEmpty)
        #expect(app.parts.fakeLogs.all.isEmpty)
        #expect(try app.ask { await $0.interrupted() } == nil)
    }

    @Test func doesNotStartWhileTheAppIsNotInFront() {
        let app = TestApp()
        app.host.allowed.withLock { $0 = false }
        app.liveWithKey()
        #expect(app.status.startFailure == .background)
        #expect(app.parts.publisher == nil)
    }

    @Test func keepsTheSameBroadcastAcrossALostConnection() throws {
        let app = TestApp(signIn: true)
        app.liveWithAccount()
        let publisher = app.publisher
        #expect(app.api.broadcasts.map(\.status) == [.live])

        publisher.lose()
        app.time.advance(ms: 15 * 60_000)
        #expect(app.status.stage == .live)
        #expect(app.api.broadcasts.map(\.status) == [.live])
        publisher.connected(reconnects: 1)
        app.time.runCurrent()
        let kinds = try #require(app.parts.fakeLogs.all.first).kinds
        #expect(kinds.count { $0 == .disconnected } == 1)
        #expect(kinds.count { $0 == .reconnected } == 1)
        #expect(publisher === app.publisher)
    }

    @Test func networkChangeWakesThePublisher() {
        let app = TestApp()
        app.liveWithKey()
        app.device.changeNetwork()
        app.time.runCurrent()
        #expect(app.publisher.told.withLock { $0.networkChanges } == 1)
    }

    @Test func restartsSendingAfterThePublisherGivesUp() {
        let app = TestApp()
        app.liveWithKey()
        app.publisher.stateSource.send(.failed(.rejected))
        app.time.advance(ms: 5_000)
        #expect(app.publisher.state.value.isLive)
        #expect(app.status.stage == .live)
    }

    @Test func keepsRestartingWhileTheServerKeepsRefusing() {
        let app = TestApp()
        app.liveWithKey()
        // 始め直しても、すぐ同じ理由で断られる。値が変わらないので、状態の知らせは届かない。
        app.publisher.told.withLock { $0.refusals = 5 }
        app.publisher.stateSource.send(.failed(.rejected))
        app.time.advance(ms: 60_000)
        #expect(app.publisher.state.value.isLive)
        #expect(app.status.stage == .live)
    }

    @Test func waitsLongerWhileRefusedAndResendsAtOnceOnANewNetwork() {
        let app = TestApp()
        app.liveWithKey()
        app.publisher.told.withLock { $0.refusals = 1_000 }
        app.publisher.stateSource.send(.failed(.rejected))
        app.time.advance(ms: 10 * 60_000)
        // 3秒ごとのままだと200回になる。
        let tried = 1_000 - app.publisher.told.withLock { $0.refusals }
        #expect((55...65).contains(tried), "\(tried)回")

        app.publisher.told.withLock { $0.refusals = 0 }
        app.device.changeNetwork()
        app.time.runCurrent()
        #expect(app.publisher.state.value.isLive)
    }

    @Test func rebuildsTheEngineWhenItFailsWhileLive() {
        let app = TestApp()
        app.liveWithKey()
        app.engine.told.withLock { $0.prepareFailures = [.camera] }
        app.engine.stateSource.send(.failed(.camera))
        app.time.advance(ms: 10_000)
        #expect(app.engine.state.value.isRunning)
        #expect(app.publisher.state.value.isLive)
        #expect(app.status.stage == .live)
    }

    @Test func publisherAndEngineFailingTogetherRecover() {
        let app = TestApp()
        app.liveWithKey()
        app.publisher.stateSource.send(.failed(.network))
        app.time.advance(ms: 2_000)
        app.engine.stateSource.send(.failed(.gpu))
        app.time.advance(ms: 20_000)
        #expect(app.engine.state.value.isRunning)
        #expect(app.publisher.state.value.isLive)
    }

    @Test func keepsRebuildingWhenTheEngineFailsAgainAtOnce() {
        let app = TestApp()
        app.liveWithKey()
        app.engine.told.withLock { $0.failuresAfterStart = 4 }
        app.engine.stateSource.send(.failed(.gpu))
        app.time.advance(ms: 120_000)
        #expect(app.engine.state.value.isRunning)
        #expect(app.publisher.state.value.isLive)
        #expect(app.status.stage == .live)
    }

    @Test func recordingGoesOnAfterTheEngineIsRebuiltUnlessTheUserStoppedIt() {
        let app = TestApp()
        app.liveWithKey()
        app.tell { await $0.toggleRecording() }
        func breakEngine() {
            // 作り直しでは、録っていた分は閉じられる。
            app.engine.recordingSource.send(.finished(files: [], failure: nil))
            app.engine.stateSource.send(.failed(.gpu))
            app.time.advance(ms: 20_000)
        }
        breakEngine()
        #expect(app.status.isRecording)
        app.tell { await $0.toggleRecording() }
        breakEngine()
        #expect(!app.status.isRecording)
    }

    @Test func cameraLostWhileAskingYouTubeIsReported() {
        let app = TestApp(signIn: true)
        let engine = app.engine
        app.api.state.withLock { $0.beforeCreate = { engine.stateSource.send(.failed(.camera)) } }
        app.liveWithAccount()
        #expect(app.status.startFailure == .camera)
        #expect(app.status.stage == .preparing)
        #expect(!app.host.running.value)
        #expect(app.engine.state.value == .ready)
    }

    @Test func cameraLostWhileConnectingIsReported() {
        let app = TestApp()
        app.parts.next.withLock { $0.neverConnect = true }
        app.liveWithKey()
        #expect(app.status.stage == .starting)
        app.engine.stateSource.send(.failed(.gpu))
        app.time.runCurrent()
        #expect(app.status.startFailure == .encoder)
    }

    @Test func unexpectedFailureWhileStartingIsReportedNotThrown() {
        let app = TestApp(signIn: true)
        app.api.state.withLock { $0.beforeCreate = { throw CocoaError(.fileNoSuchFile) } }
        app.liveWithAccount()
        #expect(app.status.startFailure == .other)
        #expect(!app.host.running.value)
    }

    @Test func endsNormallyWhenTheDeviceIsFull() {
        let app = TestApp()
        app.liveWithKey()
        app.parts.fakeProfileStore.full.withLock { $0 = true }
        app.time.advance(ms: 5_000)
        app.tell { await $0.end(completeBroadcast: true) }
        #expect(app.status.stage == .preparing)
        #expect(!app.host.running.value)
        #expect(app.history.recaps.value.count == 1)
    }

    @Test func cancellingTheStartLeavesNothingRunning() {
        let app = TestApp()
        app.parts.next.withLock { $0.neverConnect = true }
        app.liveWithKey()
        #expect(app.status.stage == .starting)
        app.tell { await $0.cancelStart() }
        #expect(app.status.stage == .preparing)
        #expect(app.status.startFailure == nil)
        #expect(!app.host.running.value)
        #expect(app.engine.state.value == .ready)
        #expect(app.publisher.told.withLock { $0.closed })
    }

    /// 準備の順番を待っているあいだにやめても、「開始中」のまま固まらない。
    @Test func cancellingWhileStillPreparingReturnsToPreparing() {
        let app = TestApp()
        _ = app.keys.save(Secret("abcd-efgh-1234"))
        app.engine.told.withLock { $0.prepareMs = 2_000 }
        app.tell { await $0.openPreview() }
        app.tell { await $0.start(.streamKey) }
        app.tell { await $0.cancelStart() }
        app.time.advance(ms: 5_000)
        #expect(app.status.stage == .preparing)
        #expect(app.status.startFailure == nil)
        #expect(app.parts.publisher == nil)
        #expect(app.engine.state.value == .ready)
        app.tell { await $0.start(.streamKey) }
        app.time.advance(ms: 5_000)
        #expect(app.status.stage == .live)
    }

    @Test func endingWhileReconnectingDoesNotSendAgain() {
        let app = TestApp(signIn: true)
        app.liveWithAccount()
        let publisher = app.publisher
        publisher.stateSource.send(.failed(.network))
        app.time.advance(ms: 1_000)
        app.tell { await $0.end(completeBroadcast: true) }
        app.time.advance(ms: 60_000)
        #expect(app.status.stage == .preparing)
        #expect(publisher.told.withLock { $0.starts } == 1)
        #expect(publisher.state.value == .idle)
        #expect(app.api.broadcasts.map(\.status) == [.complete])
    }

    @Test func endingWhileTheEngineIsBeingRebuiltDoesNotSendAgain() {
        let app = TestApp()
        app.liveWithKey()
        let publisher = app.publisher
        app.engine.told.withLock { $0.prepareMs = 4_000 }
        app.engine.stateSource.send(.failed(.gpu))
        app.time.advance(ms: 1_000)
        app.tell { await $0.end(completeBroadcast: true) }
        app.tell { await $0.end(completeBroadcast: true) }
        app.time.advance(ms: 60_000)
        #expect(app.status.stage == .preparing)
        #expect(app.engine.state.value == .idle)
        #expect(publisher.told.withLock { $0.starts } == 1)
        #expect(app.history.recaps.value.count == 1)
    }

    @Test func stoppingOnThisPhoneKeepsTheBroadcastForAnother() {
        let app = TestApp(signIn: true)
        app.liveWithAccount()
        app.tell { await $0.end(completeBroadcast: false) }
        #expect(app.api.broadcasts.map(\.status) == [.live])
        #expect(app.history.recaps.value.count == 1)
        #expect(app.history.recaps.value.first?.leftOpenBroadcastId == nil)
    }

    @Test func continuesABroadcastWithItsOwnStream() {
        let app = TestApp(signIn: true)
        app.api.put(Broadcast(
            id: "other", title: "旅の続き", privacy: .public, status: .live, boundStreamId: "stream-9", liveChatId: "chat-9", autoStop: true
        ))
        app.tell { await $0.openPreview() }
        app.tell { await $0.start(.resume(broadcastId: "other")) }
        #expect(app.status.stage == .live)
        #expect(app.api.broadcasts.first?.boundStreamId == "stream-9")
        #expect(app.api.broadcasts.first?.autoStop == false, "圏外になっただけで配信が終わらないように")
        #expect(app.chat.started.withLock { $0 } == ["chat-9"])
    }

    @Test func refusesToContinueAFinishedBroadcast() {
        let app = TestApp(signIn: true)
        app.api.put(Broadcast(id: "done", title: "終わった配信", privacy: .public, status: .complete))
        app.tell { await $0.openPreview() }
        app.tell { await $0.start(.resume(broadcastId: "done")) }
        #expect(app.status.startFailure == .broadcastEnded)
    }

    @Test func remembersABroadcastItCouldNotClose() throws {
        let app = TestApp(signIn: true)
        app.liveWithAccount()
        app.api.state.withLock { $0.nextError = .forbidden }
        app.tell { await $0.end(completeBroadcast: true) }
        let recap = try #require(app.history.recaps.value.first)
        #expect(recap.leftOpenBroadcastId == "broadcast-1")
        #expect(try app.ask { await $0.completeLeftOpen(recap) })
        #expect(app.api.broadcasts.map(\.status) == [.complete])
        #expect(app.history.recaps.value.first?.leftOpenBroadcastId == nil)
    }

    @Test func mutesDuringACallAndRestoresAfterwards() {
        let app = TestApp()
        app.liveWithKey()
        app.device.change { $0.inCall = true }
        app.time.runCurrent()
        #expect(app.engine.told.withLock { $0.audio.micMuted })
        #expect(!app.status.micMuted)
        app.device.change { $0.inCall = false }
        app.time.runCurrent()
        #expect(!app.engine.told.withLock { $0.audio.micMuted })
    }

    @Test func ownMuteSurvivesACall() {
        let app = TestApp()
        app.liveWithKey()
        app.tell { await $0.toggleMute() }
        app.device.change { $0.inCall = true }
        app.time.runCurrent()
        app.device.change { $0.inCall = false }
        app.time.runCurrent()
        #expect(app.engine.told.withLock { $0.audio.micMuted })
    }

    @Test func flippingTheCameraChangesTheSceneAndResetsZoom() {
        let app = TestApp()
        app.liveWithKey()
        app.tell {
            await $0.setZoom(4)
            await $0.setTorch(true)
            await $0.flipCamera()
        }
        #expect(app.engine.told.withLock { $0.scene?.camera?.facing } == .front)
        #expect(app.engine.told.withLock { $0.camera.zoom } == 1)
        #expect(!app.engine.told.withLock { $0.camera.torch })
        app.tell { await $0.setTorch(true) }
        #expect(!app.status.camera.torch, "前のカメラにライトは無い")
    }

    @Test func recordingFailureDoesNotStopTheStream() {
        let app = TestApp()
        app.change { $0.autoRecord = true }
        app.liveWithKey()
        #expect(app.status.isRecording)
        app.engine.recordingSource.send(.finished(files: [], failure: .noSpace))
        app.time.runCurrent()
        #expect(app.status.stage == .live)
        #expect(app.status.publish.isLive)
        app.tell { await $0.end(completeBroadcast: true) }
        #expect(app.history.recaps.value.first?.recordingInterrupted == true)
    }

    @Test func keepsTheNamesOfTheRecordingsInTheRecap() {
        let app = TestApp()
        app.change { $0.autoRecord = true }
        app.liveWithKey()
        app.time.advance(ms: 3_000)
        app.tell { await $0.end(completeBroadcast: true) }
        #expect(app.history.recaps.value.first?.recordings == ["recording-1.mp4"])
        #expect(app.history.recaps.value.first?.recordingInterrupted == false)
    }

    @Test func switchedOffFeaturesDisappearFromTheVideo() {
        let app = TestApp(remoteJson: #"{"version":1,"disable":[{"feature":"WIDGET"},{"feature":"DUAL_CAMERA"},{"feature":"SOMETHING_NEW"}]}"#)
        app.changeScene { try $0.withPip(true).addingLayer(NewLayers.widget("https://example.com/w", .portrait)) }
        #expect(app.engine.told.withLock { $0.scene?.layers.map(\.id) } == ["camera"])
        // 保存した場面には残っている。
        #expect(app.scenes.value.active?.layers.count == 3)
    }

    @Test func aPipBeingDraggedIsShownButSavedOnlyAtTheEnd() throws {
        let app = TestApp()
        app.changeScene { try $0.withPip(true) }
        func shown() -> Frame? { app.engine.told.withLock { $0.scene?.pip?.frame } }
        let before = try #require(app.scenes.value.active?.pip?.frame)
        let moved = before.pipMoved(-0.3, 0.2)
        app.tell { await $0.showPip(moved) }
        #expect(shown() == moved && app.scenes.value.active?.pip?.frame == before)
        app.tell { await $0.changePip { var pip = $0.shaped(.round, .portrait); pip.frame = moved; return pip } }
        #expect(shown() == moved && app.scenes.value.active?.pip?.frame == moved && app.scenes.value.active?.pip?.cornerRadius == 1)
        // 元の場所に戻して離しても、途中の絵のまま残らない。
        app.tell { await $0.showPip(before) }
        app.tell { await $0.changePip { $0 } }
        #expect(shown() == moved)
    }

    @Test func usesTheSuggestedQualityUntilTheUserDeclines() throws {
        let app = TestApp()
        let lower = try QualityTarget(resolution: .p720, fps: 30, videoBitrateKbps: 4_000)
        let suggestion = StartSuggestion(config: try QualityConfig(target: lower), reasons: [.heatHistory])
        app.parts.personalizer.suggestion.withLock { $0 = suggestion }
        app.tell { await $0.openPreview() }
        #expect(app.engine.told.withLock { $0.quality?.resolution } == .p720)
        app.tell { await $0.useOwnSettings() }
        #expect(app.engine.told.withLock { $0.quality?.resolution } == .p1080)
    }

    @Test func endingBringsTheZoomBack() {
        let app = TestApp()
        app.liveWithKey()
        app.tell { await $0.setZoom(0.5) }
        #expect(app.engine.told.withLock { $0.camera.zoom } == 0.5)
        app.tell { await $0.end(completeBroadcast: true) }
        app.time.advance(ms: 1_000)
        #expect(app.status.stage == .preparing && app.status.camera.zoom == 1)
        #expect(app.engine.told.withLock { $0.camera.zoom } == 1)
    }

    /// 準備の画面でも、熱で小窓が写真になった理由を出し、冷めたら開き直さずに戻す。
    @Test func theInsetFollowsTheHeatWhilePreparing() throws {
        let app = TestApp()
        app.changeScene { try $0.withPip(true) }
        app.tell { await $0.openPreview() }
        app.device.change { $0.thermal = .severe }
        app.time.runCurrent()
        app.engine.statsSource.send(EngineStats(heldInset: .photo))
        app.time.runCurrent()
        #expect(app.engine.told.withLock { $0.quality?.thermalLevel } == .hot)
        #expect(insetNotice(app.status)?.text == "端末が熱いため、小窓を写真にしています。冷めたら動く映像に戻します。")
        app.device.change { $0.thermal = ThermalStatus.none }
        app.engine.statsSource.send(EngineStats())
        app.time.runCurrent()
        #expect(app.engine.told.withLock { $0.quality?.thermalLevel } == .normal)
        #expect(insetNotice(app.status) == nil)
        app.liveWithKey()
        #expect(app.engine.told.withLock { $0.prepared.count } == 1, "熱が変わっただけでは、カメラを開き直さない")
    }

    @Test func tellsWhenCommentsStayUnreadable() {
        let app = TestApp(signIn: true)
        app.liveWithAccount()
        app.chat.connection(.retrying)
        app.time.advance(ms: 20_000)
        #expect(!app.status.chatStalled, "すぐ直ることが多い")
        app.chat.connection(.live)
        app.time.advance(ms: 1_000)
        app.chat.connection(.retrying)
        app.time.advance(ms: 29_000)
        #expect(!app.status.chatStalled)
        app.time.advance(ms: 2_000)
        #expect(app.status.chatStalled)
        app.chat.connection(.live)
        app.time.runCurrent()
        #expect(!app.status.chatStalled)
        app.chat.connection(.retrying)
        app.time.advance(ms: 31_000)
        app.tell { await $0.end(completeBroadcast: true) }
        app.time.advance(ms: 1_000)
        #expect(!app.status.chatStalled)
    }

    @Test func releasesTheCameraInTheBackgroundOnlyWhenNotLive() {
        let app = TestApp()
        app.tell { await $0.openPreview() }
        app.tell { await $0.closePreview() }
        #expect(app.engine.state.value == .idle)
        app.liveWithKey()
        app.tell { await $0.closePreview() }
        #expect(app.engine.state.value.isRunning)
    }

    @Test func offersToContinueAfterACrash() throws {
        let first = TestApp(signIn: true)
        first.liveWithAccount()
        first.chat.receive(text(first, "a", "こんにちは"))
        first.time.advance(ms: 61_000)
        first.crash()
        let second = TestApp(signIn: true, time: first.time, directory: first.directory, logs: first.parts.fakeLogs)
        try FileManager.default.createDirectory(at: second.recordingDirectory, withIntermediateDirectories: true)
        for name in ["recording-1.mp4", "recording-2.mp4.part"] {
            let file = second.recordingDirectory.appendingPathComponent(name)
            try Data("x".utf8).write(to: file)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: Double(first.time.epochMs()) / 1_000)], ofItemAtPath: file.path
            )
        }
        let interrupted = try #require(try second.ask { await $0.interrupted() })
        #expect(interrupted.broadcastId == "broadcast-1")
        #expect(interrupted.title == "朝の散歩")
        second.tell { await $0.keepInterrupted(interrupted) }
        #expect(try second.ask { await $0.interrupted() } == nil)
        let recap = try #require(second.history.recaps.value.first)
        #expect(recap.title == "朝の散歩")
        let store = second.history
        try second.time.run { await store.loadInsights(recap.id) }
        #expect(store.recaps.value.first?.insights?.chat.map(\.value) == [1], "落ちる前までの移り変わり")
        // 書きかけは再生できないので、見せない。
        #expect(recap.recordings == ["recording-1.mp4"])
    }

    @Test func showsSupportOneByOneOnTheVideo() {
        let app = TestApp(signIn: true)
        app.changeScene { try $0.addingLayer(NewLayers.alert(.portrait)) }
        app.liveWithAccount()
        app.chat.receive(superChat(app, "old", agoMs: 60_000), superChat(app, "1"), superChat(app, "2"))
        app.time.runCurrent()
        #expect(app.engine.told.withLock { $0.overlay.alert?.event.id } == "1")
        app.time.advance(ms: 8_500)
        #expect(app.engine.told.withLock { $0.overlay.alert?.event.id } == "2")
        app.time.advance(ms: 8_500)
        #expect(app.engine.told.withLock { $0.overlay.alert } == nil)
    }

    @Test func alertLayerIsRequiredToShowSupport() {
        let app = TestApp(signIn: true)
        app.liveWithAccount()
        app.chat.receive(superChat(app, "1"))
        app.time.runCurrent()
        #expect(app.engine.told.withLock { $0.overlay.alert } == nil)
        // あとから置いても、古い通知はまとめて鳴らない。
        app.changeScene { try $0.addingLayer(NewLayers.alert(.portrait)) }
        app.time.advance(ms: 1_000)
        #expect(app.engine.told.withLock { $0.overlay.alert } == nil)
    }

    /// よく使う設定の提案があっても、最後に使った補正と場面のまま開く。
    @Test func opensWithWhatWasUsedLast() throws {
        let app = TestApp()
        let chosen = try EffectSettings(smoothing: 0.6)
        app.change { $0.effects = chosen }
        let scenes = app.scenes
        app.time.launch {
            await scenes.update { SceneCollection(activeSceneId: $0.activeSceneId, scenes: $0.scenes + [Scene(id: "old", name: "前の場面")]) }
        }
        app.time.runCurrent()
        let suggestion = StartSuggestion(config: QualityConfig(), sceneId: "old", effects: EffectSettings(), reasons: [.usage])
        app.parts.personalizer.suggestion.withLock { $0 = suggestion }
        app.tell { await $0.openPreview() }
        #expect(app.settings.value.effects == chosen)
        #expect(app.engine.told.withLock { $0.effects } == chosen)
        #expect(app.scenes.value.activeSceneId != "old")
    }

    @Test func startsAlreadyLoweredWhenThePhoneIsHot() throws {
        let app = TestApp()
        app.device.change { $0.thermal = .critical }
        app.tell { await $0.openPreview() }
        let prepared = try #require(app.engine.told.withLock { $0.config }).quality
        #expect(prepared.resolution == .p480)
        #expect(prepared.preview == .full, "準備の画面では映りを見せる")

        app.liveWithKey()
        #expect(app.engine.told.withLock { $0.quality?.resolution } == .p480)
        #expect(app.engine.told.withLock { $0.quality?.preview } == .off)
        app.time.advance(ms: 2_000)
        #expect(app.parts.fakeLogs.all.first?.kinds.contains(.qualityChanged) == false, "始めた直後に画質を変えない")
        #expect(app.status.stage == .live)
    }

    /// iPhone は電池の温度が取れない代わりに、カメラの圧力を熱の入力に使う。
    @Test func cameraPressureLowersTheQuality() {
        let app = TestApp()
        app.liveWithKey()
        app.time.advance(ms: 1_000)
        app.engine.statsSource.send(EngineStats(cameraStatus: .critical))
        app.time.advance(ms: 1_000)
        #expect(app.status.quality?.thermalLevel == .critical)
        #expect(app.parts.fakeLogs.all.first?.kinds.contains(.qualityChanged) == true)
    }

    @Test func picksOutSpamButNeverRemovesItByItself() throws {
        let app = TestApp(signIn: true)
        app.liveWithAccount()
        for n in 0..<4 { app.chat.receive(text(app, "t\(n)", "登録して", from: "c")) }
        app.time.runCurrent()
        let suspect = try #require(app.controller.suspects.value.first)
        #expect(app.controller.suspects.value.count == 1)
        #expect(suspect.event.id == "t3")
        #expect(app.chat.display.value.events.count == 4)
        #expect(app.api.state.withLock { $0.deleted.isEmpty })

        app.tell { await $0.notSpam("t3") }
        #expect(app.controller.suspects.value.isEmpty)
        app.chat.receive(text(app, "t4", "登録して", from: "c"))
        app.time.runCurrent()
        #expect(app.controller.suspects.value.count == 1)
        // YouTube で追放された人のものは、もう並べない。
        app.chat.receive(.userBanned(ChatEvent.UserBanned(id: "b", publishedAtMs: app.time.epochMs(), bannedChannelId: "c")))
        app.time.runCurrent()
        #expect(app.controller.suspects.value.isEmpty)
    }

    // MARK: iPhone で足した場面

    /// 高い画質で始められなければ、下げて始める（F-27）。
    @Test func fallsBackToH264At1080pWhenTheEncoderRefuses() throws {
        let app = TestApp()
        let high = try QualityTarget(resolution: .p1440, fps: 60, videoBitrateKbps: 18_000)
        app.change {
            $0.quality = high
            $0.hevc = true
        }
        app.engine.told.withLock { $0.prepareFailures = [.encoder, .encoder] }
        app.liveWithKey()
        #expect(app.status.stage == .live)
        #expect(app.status.startedLowered)
        let config = try #require(app.engine.told.withLock { $0.config })
        #expect(config.codec == .h264)
        #expect(config.quality.resolution == .p1080)
        #expect(config.quality.fps == 30)
        #expect(app.settings.value.hevc, "選んだ設定は変えない")
    }

    @Test func neverAsksForMoreThanThePhoneCanDo() throws {
        let app = TestApp(capabilities: EngineCapabilities(cameras: [CameraCapabilities(facing: .back)]))
        let high = try QualityTarget(resolution: .p1440, fps: 60, videoBitrateKbps: 18_000)
        app.change {
            $0.quality = high
            $0.hevc = true
        }
        app.tell { await $0.openPreview() }
        let config = try #require(app.engine.told.withLock { $0.config })
        #expect(config.codec == .h264)
        #expect(config.quality.resolution == .p1080)
        #expect(config.quality.fps == 30)
    }

    @Test func overlaysOnlyTheLatestCommentsAndHidesThemInTime() {
        let app = TestApp(signIn: true)
        app.changeScene { scene in
            try scene.addingLayer(.comments(Layer.Comments(id: "flow", frame: .full, maxCount: 2, hideAfterMs: 5_000)))
        }
        app.liveWithAccount()
        app.chat.receive(text(app, "a", "1"), text(app, "b", "2"))
        app.time.advance(ms: 3_000)
        app.chat.receive(text(app, "c", "3"))
        app.time.runCurrent()
        func shown() -> [String] { app.engine.told.withLock { $0.overlay.comments.map(\.id) } }
        #expect(shown() == ["b", "c"])
        // 非表示にしたコメントは、配信からも消える。
        app.chat.removeLocally(eventId: "c")
        app.time.runCurrent()
        #expect(shown() == ["a", "b"])
        app.time.advance(ms: 2_500)
        #expect(shown().isEmpty)
    }

    @Test func unpinsAfterTheChosenTime() {
        let app = TestApp(signIn: true)
        app.changeScene { scene in
            try scene.addingLayer(.pinnedComment(Layer.PinnedComment(id: "pin", frame: .full, hideAfterMs: 10_000)))
        }
        app.liveWithAccount()
        app.chat.receive(text(app, "a", "こんにちは"))
        #expect(app.chat.pin(eventId: "a"))
        app.time.advance(ms: 9_000)
        #expect(app.engine.told.withLock { $0.overlay.pinnedComment?.id } == "a")
        app.time.advance(ms: 2_000)
        #expect(app.engine.told.withLock { $0.overlay.pinnedComment } == nil)
    }

    @Test func playsTheOpeningOnceThenShowsTheMainScene() {
        let app = TestApp()
        let scenes = app.scenes
        app.time.launch {
            await scenes.update { all in
                var next = try all.addingScene(Scene(id: "intro", name: "オープニング"))
                next.activeSceneId = all.activeSceneId
                next.opening = Opening(sceneId: "intro", durationMs: 20_000)
                return next
            }
        }
        app.liveWithKey()
        func shown() -> String? { app.engine.told.withLock { $0.scene?.id } }
        #expect(shown() == "intro")
        app.time.advance(ms: 21_000)
        #expect(shown() == "main")
        #expect(!app.status.opening)
    }

    @Test func duringTheOpeningOnlyItsOwnLayersShowSupportAndComments() {
        let app = TestApp(signIn: true)
        app.changeScene { try $0.addingLayer(NewLayers.alert(.portrait)).addingLayer(.comments(Layer.Comments(id: "flow", frame: .full))) }
        let scenes = app.scenes
        app.time.launch {
            await scenes.update { all in
                var next = try all.addingScene(Scene(id: "intro", name: "オープニング"))
                next.activeSceneId = all.activeSceneId
                next.opening = Opening(sceneId: "intro", durationMs: 20_000)
                return next
            }
        }
        app.liveWithAccount()
        app.chat.receive(superChat(app, "1"), text(app, "a", "こんにちは"))
        app.time.runCurrent()
        #expect(app.engine.told.withLock { $0.overlay.alert } == nil, "映っていない場面の通知を鳴らさない")
        #expect(app.engine.told.withLock { $0.overlay.comments }.isEmpty)
        app.time.advance(ms: 21_000)
        #expect(app.engine.told.withLock { $0.overlay.comments.map(\.id) } == ["1", "a"], "本編に移ったら、新しいコメントを待たずに出す")
        app.chat.receive(superChat(app, "2"))
        app.time.runCurrent()
        #expect(app.engine.told.withLock { $0.overlay.alert?.event.id } == "2")
    }

    @Test func theOpeningEndsWhenAnotherSceneIsChosenAndIsNotPlayedOnResume() async throws {
        let app = TestApp(signIn: true)
        let scenes = app.scenes
        app.time.launch {
            await scenes.update { all in
                var next = try all.addingScene(Scene(id: "intro", name: "オープニング")).addingScene(Scene(id: "third", name: "ほか"))
                next.activeSceneId = all.activeSceneId
                next.opening = Opening(sceneId: "intro", durationMs: 20_000)
                return next
            }
        }
        app.liveWithAccount()
        func shown() -> String? { app.engine.told.withLock { $0.scene?.id } }
        #expect(shown() == "intro")
        app.time.launch { await scenes.update { $0.switching(to: "third") } }
        app.time.runCurrent()
        #expect(shown() == "third")
        app.tell { await $0.end(completeBroadcast: false) }
        app.tell { await $0.start(.resume(broadcastId: "broadcast-1")) }
        #expect(app.status.stage == .live)
        #expect(shown() == "third", "見ている人には、同じ配信の続き")
    }

    /// 仕様3-1章：足した機能は、どれも遠隔の設定で止められる。保存した場面と設定は変えない。
    @Test func everythingAddedCanBeStoppedFromAfar() throws {
        let stopped = ["QR", "DRAWING", "MOTION", "MANUAL_CAMERA", "HIGH_QUALITY", "EXTERNAL_MIC", "HEVC"]
        let rules = stopped.map { #"{"feature":"\#($0)"}"# }.joined(separator: ",")
        let app = TestApp(remoteJson: #"{"version":1,"disable":[\#(rules)]}"#)
        app.change {
            $0.quality = try! QualityTarget(resolution: .p1440, fps: 60, videoBitrateKbps: 18_000)
            $0.hevc = true
            $0.microphoneId = "usb"
        }
        app.changeScene { scene in
            var words = Layer.Text(id: "words", frame: .full, text: "流れる文字")
            words.motion = .scroll
            return try [NewLayers.qr("https://example.invalid/", .portrait), NewLayers.drawing(), .text(words)].reduce(scene) { try $0.addingLayer($1) }
        }
        app.liveWithKey()
        app.tell { await $0.adjustCamera { $0.iso = 400 } }
        let told = app.engine.told.withLock { $0 }
        let config = try #require(told.config)
        #expect(config.quality.resolution == .p1080 && config.quality.fps == 30 && config.codec == .h264 && !config.animatedImages)
        #expect(told.camera.iso == nil && told.audio.inputId == nil)
        let layers = try #require(told.scene?.layers)
        #expect(layers.count == 2)
        #expect(layers.contains { if case .text(let text) = $0 { text.motion == .none } else { false } })
        #expect(app.scenes.value.active?.layers.count == 4)
        #expect(app.settings.value.quality.resolution == .p1440)
    }

    /// 何が動いていて熱くなったかを、記録から引けるようにする。
    @Test func recordsWhatWasSwitchedOnAndWhichSettingsWereInForce() throws {
        let app = TestApp(remoteJson: #"{"version":1,"revision":"r7","disable":[{"feature":"NO_SUCH"}]}"#)
        app.liveWithKey()
        app.change { $0.effects = try! EffectSettings(smoothing: 0.5) }
        app.changeScene { try $0.addingLayer(NewLayers.qr("https://example.invalid/", .portrait)) }
        app.tell { await $0.adjustCamera { $0.exposureEv = 1 } }
        app.tell { await $0.setRecording(true) }
        app.time.advance(ms: 2_000)
        app.tell { await $0.adjustCamera { $0.exposureEv = 0 } }
        app.engine.problemsSource.send(EngineProblems(active: [.microphone]))
        app.time.advance(ms: 2_000)
        let log = try #require(app.parts.fakeLogs.all.first)
        #expect(log.header.remoteRevision == "r7")
        func marked(_ kind: MarkKind) -> [String] { log.marks.withLock { $0.filter { $0.kind == kind }.map(\.detail) } }
        #expect(marked(.featureOn).sorted() == ["BEAUTY", "MANUAL_CAMERA", "QR", "RECORDING"])
        #expect(marked(.featureOff) == ["MANUAL_CAMERA"])
        #expect(marked(.error).filter { !$0.hasPrefix("remote:") } == ["MICROPHONE"])
        #expect(marked(.error).count == 2)
    }

    @Test func remoteSettingsDoNotChangeWhileLive() {
        let app = TestApp()
        app.liveWithKey()
        let context = RemoteContext(appVersion: "1.0.0", deviceModel: "iPhone12,3", osMajor: 18)
        app.remote.send(RemoteConfig.parse(#"{"version":1,"disable":[{"feature":"RECORDING"}]}"#, context: context)!)
        app.time.runCurrent()
        #expect(app.controller.remote.value.isOn(.recording))
        app.tell { await $0.end(completeBroadcast: true) }
        #expect(!app.controller.remote.value.isOn(.recording))
    }

    @Test func readsAPublicChatWithoutABroadcastOfItsOwn() {
        let app = TestApp(signIn: true)
        app.tell { await $0.readPublicChat(PublicLive(videoId: "v", title: "公開の配信", liveChatId: "public-chat")) }
        #expect(app.chat.started.withLock { $0 } == ["public-chat"])
        app.tell { await $0.readPublicChat(nil) }
        #expect(app.chat.state.value.connection == .stopped)
    }

    private func superChat(_ app: TestApp, _ id: String, agoMs: Int64 = 0) -> ChatEvent {
        .superChat(ChatEvent.SuperChat(
            id: id, publishedAtMs: app.time.epochMs() - agoMs, author: ChatAuthor(channelId: "c\(id)", displayName: "視聴者\(id)"),
            amount: ChatAmount(micros: 500_000_000, currency: "JPY", display: "￥500"), tier: 2, text: ""
        ))
    }

    private func text(_ app: TestApp, _ id: String, _ text: String, from: String = "viewer") -> ChatEvent {
        .text(ChatEvent.Text(id: id, publishedAtMs: app.time.epochMs(), author: ChatAuthor(channelId: from, displayName: "だれか"), text: text))
    }
}
