import Foundation
import LiveCore
import LiveCoreTesting
import LiveMediaCore
import Synchronization
import Testing
@testable import LiveApp

private func directory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("liveapp-\(UUID().uuidString)")
}

private let viewer = ChatAuthor(channelId: "c1", displayName: "視聴者")

private func text(_ id: String, _ text: String = "こんにちは", from author: ChatAuthor = viewer, atMs: Int64 = 0) -> ChatEvent {
    .text(ChatEvent.Text(id: id, publishedAtMs: atMs, author: author, text: text))
}

struct StoreTests {
    @Test func settingsSurviveARestart() async {
        let place = directory()
        let store = SettingsStore(directory: place)
        #expect(await store.save {
            $0.title = "朝の散歩"
            $0.hevc = true
            $0.bgm = BgmChoice(assetIds: ["a.m4a"])
        })
        let again = SettingsStore(directory: place)
        #expect(again.value == store.value)
        #expect(again.value.bgm?.duckWhileSpeaking == true)
    }

    /// 古い版が残した、欄の足りない設定も読める。範囲の外は収める。
    @Test func readsSettingsFromAnOlderVersion() throws {
        let place = directory()
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data(#"{"title":"前の題","keyFrameSec":9,"recordSplitMinutes":0,"mix":{"mic":0.5}}"#.utf8)
            .write(to: place.appendingPathComponent("settings.json"))
        let settings = SettingsStore(directory: place).value
        #expect(settings.title == "前の題")
        #expect(settings.keyFrameSec == 3)
        #expect(settings.recordSplitMinutes == 1)
        #expect(settings.mix.mic == 0.5)
        #expect(settings.mix.alert == 1)
        #expect(settings.privacy == .unlisted)
    }

    @Test func brokenSettingsStartFromTheDefaults() throws {
        let place = directory()
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: place.appendingPathComponent("settings.json"))
        #expect(SettingsStore(directory: place).value == AppSettings())
    }

    @Test func doesNotPretendToHaveSaved() async throws {
        // 置き場の名前がファイルで塞がっていて、書けない。
        let place = directory()
        try Data().write(to: place)
        let store = SettingsStore(directory: place)
        #expect(await !store.save { $0.title = "x" })
        #expect(store.value.title.isEmpty)
    }

    @Test func manySavesAtOnceKeepEveryChange() async {
        let store = SettingsStore(directory: directory())
        await withTaskGroup(of: Void.self) { group in
            for n in 0..<40 { group.addTask { await store.save { $0.readNotices.insert("\(n)") } } }
        }
        #expect(store.value.readNotices.count == 40)
    }

    @Test func keepsOnlyTheNewestRecaps() async {
        let place = directory()
        let store = RecapStore(directory: place)
        var dropped: [String] = []
        for n in 0...RecapStore.max { dropped += await store.add(recap("s\(n)")).map(\.id) }
        #expect(dropped == ["s0"])
        #expect(RecapStore(directory: place).recaps.value.first?.id == "s\(RecapStore.max)")
    }

    private func recap(_ id: String) -> Recap {
        let json = """
        {"header":{"sessionId":"\(id)","startedAtEpochMs":0,"deviceModel":"","osVersion":"","appVersion":""},"durationMs":1,
        "sampleCount":0,"averageKbps":0,"averageFps":0,"disconnects":0,"disconnectedMs":0,"droppedByEncoder":0,"droppedByNetwork":0,"chatReceived":0}
        """
        return Recap(summary: try! LiveCasterJSON.decode(SessionSummary.self, from: Data(json.utf8)))
    }

    @Test(arguments: [
        (" abcd-efgh-1234\n", "abcd-efgh-1234"), ("abcd efgh 1234", nil), ("あいうえおかきくけこ", nil), ("short", nil),
        (String(repeating: "a", count: 129), nil),
    ] as [(String, String?)])
    func normalizesStreamKeys(input: String, expected: String?) {
        #expect(StreamKeyStore.normalize(input)?.value == expected)
    }

    @Test func aKeyThatCouldNotBeSavedIsNotShownAsSaved() {
        let vault = MemoryVault()
        vault.broken.withLock { $0 = true }
        let keys = StreamKeyStore(vault: vault)
        #expect(!keys.save(Secret("abcd-efgh")))
        #expect(!keys.hasKey.value)
    }

    @Test func keepsTheGoogleGrantOnlyInTheVault() {
        let vault = MemoryVault()
        let store = VaultGrantStore(vault: vault)
        store.save(OAuthGrant(accessToken: Secret("access"), expiresAtMs: 5, refreshToken: Secret("refresh"), scopes: ["a"]))
        let loaded = VaultGrantStore(vault: vault).load()
        #expect(loaded?.refreshToken?.value == "refresh")
        #expect(loaded?.expiresAtMs == 5)
        #expect(loaded?.scopes == ["a"])
        store.clear()
        #expect(store.load() == nil)
    }

    @Test func assetsAreCopiedRenamedAndRemoved() async throws {
        let place = directory()
        let library = AssetLibrary(directory: place, clock: SystemLiveClock())
        let original = directory().appendingPathExtension("PNG")
        try Data("画像".utf8).write(to: original)
        let asset = try #require(await library.add(file: original, name: "ロゴ", kind: .image))
        try FileManager.default.removeItem(at: original)
        let url = try #require(library.resolve(asset.id))
        #expect(try Data(contentsOf: url) == Data("画像".utf8))
        #expect(url.pathExtension == "png")
        #expect(library.resolve("../settings.json") == nil, "置き場の外は引けない")

        await library.rename(asset.id, to: "新しいロゴ")
        #expect(AssetLibrary(directory: place, clock: SystemLiveClock()).assets.value.first?.name == "新しいロゴ")
        await library.remove(asset.id)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(AssetLibrary(directory: place, clock: SystemLiveClock()).assets.value.isEmpty)
    }

    @Test func bigAssetsLeaveRoomForRecording() async throws {
        let video = directory().appendingPathExtension("mov")
        #expect(FileManager.default.createFile(atPath: video.path, contents: nil))
        let file = try FileHandle(forWritingTo: video)
        try file.truncate(atOffset: 20_000_000)
        try file.close()
        func library(_ free: Int64) -> AssetLibrary { AssetLibrary(directory: directory(), clock: SystemLiveClock(), freeBytes: { _ in free }) }
        #expect(await library(1_520_000_000).hasRoom(for: video))
        #expect(await !library(1_519_999_999).hasRoom(for: video), "写したあとに録画が止まる")
        let small = directory().appendingPathExtension("mp3")
        try Data([1]).write(to: small)
        #expect(await library(0).hasRoom(for: small), "小さいものは空きを見ない")
    }

    @Test func assetsWhoseFileIsGoneAreNotListed() async throws {
        let place = directory()
        let library = AssetLibrary(directory: place, clock: SystemLiveClock())
        let asset = try #require(await library.add(data: Data([1]), name: "曲", kind: .audio, fileExtension: "m4a"))
        try FileManager.default.removeItem(at: place.appendingPathComponent(asset.id))
        #expect(AssetLibrary(directory: place, clock: SystemLiveClock()).assets.value.isEmpty)
        #expect(await library.add(data: Data(), name: "空", kind: .audio, fileExtension: "m4a") == nil)
    }
}

struct SceneTests {
    @Test func rejectsChangesThatBreakTheRules() async throws {
        let scenes = SceneRepository(store: FakeSceneStore())
        for n in 0..<3 {
            guard case .done = await scenes.update({ try $0.changingActive { try $0.addingLayer(NewLayers.widget("https://example.com/\(n)", .portrait)) } })
            else { return #expect(Bool(false), "\(n) 枚目が置けない") }
        }
        guard case .rejected = await scenes.update({ try $0.changingActive { try $0.addingLayer(NewLayers.widget("https://example.com/4", .portrait)) } })
        else { return #expect(Bool(false), "4枚目が置けた") }
        #expect(scenes.value.active?.layers.count == 4)
    }

    @Test func undoTreatsOneDragAsOneStep() throws {
        var draft = SceneDraft(try Scene(id: "s", name: "場面").withPinnedComment())
        let added = draft.add(NewLayers.text("こんにちは"))
        #expect(added)
        let id = try #require(draft.selectedId)
        for x in [0.1, 0.2, 0.3] as [Float] {
            draft.change(group: "move") { try $0.updatingLayer(id) { $0.frame.x = x } }
        }
        draft.endGroup()
        #expect(draft.selected?.frame.x == 0.3)
        draft.undo()
        #expect(draft.selected?.frame.x == 0.08)
        draft.undo()
        #expect(draft.selected == nil, "足す前に戻ったら、選んだままにしない")
        #expect(!draft.canUndo)
        #expect(!draft.isChanged)
    }

    @Test func everyNewLayerFitsInBothDirections() throws {
        for orientation in [Orientation.portrait, .landscape] {
            var scene = Scene(id: "s", name: "場面", orientation: orientation)
            scene = try scene.withPip(true).withPinnedComment()
            for layer in [
                NewLayers.text("題"), NewLayers.clock(orientation), NewLayers.alert(orientation), NewLayers.widget("https://example.com", orientation),
                NewLayers.image("a.png", ratio: 0.2, orientation), NewLayers.playlist(["a.mp4"], orientation),
                NewLayers.qr("https://example.com", orientation), NewLayers.comments(orientation), NewLayers.captions(orientation),
                NewLayers.feed(.externalCamera, orientation),
            ] {
                let frame = layer.frame
                #expect(frame.x >= 0 && frame.y >= 0 && frame.x + frame.width <= 1.001 && frame.y + frame.height <= 1.001, "\(layer.label)")
                scene = try scene.addingLayer(layer)
            }
            try SceneCodec.validate(SceneCollection(activeSceneId: "s", scenes: [scene]))
        }
    }

    @Test func turningThePhoneUsesASceneForThatDirection() {
        let all = SceneCollection(activeSceneId: "p", scenes: [Scene(id: "p", name: "縦")])
        let turned = all.active(for: .landscape)
        #expect(turned.active?.orientation == .landscape)
        #expect(turned.scenes.count == 2)
        #expect(turned.active(for: .portrait).activeSceneId == "p")
    }

    @Test func touchPicksTheFrontmostLayerEvenWhenTilted() throws {
        let tall = Frame(x: 0.4, y: 0.1, width: 0.2, height: 0.8, rotationDeg: 90)
        let scene = try Scene(id: "s", name: "場面", orientation: .landscape)
            .addingLayer(.text(Layer.Text(id: "a", frame: .full, text: "下")))
            .addingLayer(.text(Layer.Text(id: "b", frame: tall, text: "上")))
        let aspect: Float = 16 / 9
        #expect(scene.layerId(atX: 0.5, y: 0.5, aspect: aspect) == "b")
        #expect(scene.layerId(atX: 0.32, y: 0.5, aspect: aspect) == "b", "横倒しなので、左右に長い")
        #expect(scene.layerId(atX: 0.5, y: 0.15, aspect: aspect) == "a")
        #expect(Scene(id: "s", name: "場面").layerId(atX: 0.5, y: 0.5, aspect: aspect) == (Scene.defaultLayers[0].locked ? nil : "camera"))
        #expect(abs(tall.placed(column: 2, row: 0).x - 0.76) < 0.001)
    }

    @Test func snapsToStraightAngles() {
        #expect(Frame(x: 0, y: 0, width: 1, height: 1, rotationDeg: 88).snapped.rotationDeg == 90)
        #expect(Frame(x: 0, y: 0, width: 1, height: 1, rotationDeg: 358).snapped.rotationDeg == 0)
        #expect(Frame(x: 0, y: 0, width: 1, height: 1, rotationDeg: 45).snapped.rotationDeg == 45)
    }
}

struct RemoteTests {
    private let context = RemoteContext(appVersion: "1.0.0", deviceModel: "iPhone12,3", osMajor: 18)

    @Test func aMistakeInWhatIsShownDoesNotLoseTheStopOrder() throws {
        let config = try #require(RemoteConfig.parse(
            #"{"version":1,"disable":[{"feature":"RECORDING"}],"notices":"書き間違い"}"#, context: context
        ))
        #expect(!config.isOn(.recording))
        #expect(config.notices.isEmpty)
        #expect(config.presets == EffectPreset.builtIn)
    }

    @Test func ignoresWhatIsNotAConfig() {
        #expect(RemoteConfig.parse("<html>", context: context) == nil)
        #expect(RemoteConfig.parse("[]", context: context) == nil)
        #expect(RemoteConfig.parse(#"{"version":99}"#, context: context) == nil)
    }

    private final class Answers: Downloader {
        let next: Mutex<[Fetched]>
        let etags = Mutex<[String?]>([])
        init(_ answers: Fetched...) { next = Mutex(answers) }
        func get(_ url: String, etag: String?, maxBytes: Int) async throws -> Fetched {
            etags.withLock { $0.append(etag) }
            guard let answer = next.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw ContractError("圏外") }
            return answer
        }
    }

    @Test func keepsTheLastConfigWhenOffline() async {
        let place = directory()
        let answers = Answers(.fresh(Data(#"{"version":1,"recommendedIosBuild":7}"#.utf8), etag: "e1"), .notModified)
        let first = RemoteConfigRepository(url: "https://example.com/c.json", directory: place, context: context, downloader: answers)
        await first.refresh()
        await first.refresh()
        #expect(answers.etags.withLock { $0 } == [nil, "e1"])
        #expect(first.config.value.recommendedBuild == 7)
        let offline = RemoteConfigRepository(url: "https://example.com/c.json", directory: place, context: context, downloader: NoNetwork())
        await offline.refresh()
        #expect(offline.config.value.recommendedBuild == 7)
    }

    @Test func fetchesAgainEveryHourWhileTheAppStaysOpen() {
        let time = VirtualTime()
        let answers = Answers(.fresh(Data(#"{"version":1,"recommendedIosBuild":7}"#.utf8), etag: "e1"), .notModified)
        let remote = RemoteConfigRepository(
            url: "https://example.com/c.json", directory: directory(), context: context, downloader: answers, lane: InlineLane()
        )
        let run = time.launch { await remote.keepFresh(clock: time) }
        time.runCurrent()
        #expect(answers.etags.withLock { $0 } == [nil])
        time.advance(ms: 59 * 60_000)
        #expect(answers.etags.withLock { $0 } == [nil])
        time.advance(ms: 2 * 60 * 60_000)
        #expect(answers.etags.withLock { $0 } == [nil, "e1", "e1"], "圏外でも、次の1時間にまた取りに行く")
        #expect(remote.config.value.recommendedBuild == 7)
        run.cancel()
        time.advance(ms: 60 * 60_000)
        #expect(answers.etags.withLock { $0.count } == 3)
    }

    @Test func aVersionWithoutAnAddressNeverConnects() async {
        let answers = Answers(.fresh(Data(), etag: nil))
        await RemoteConfigRepository(url: "", directory: directory(), context: context, downloader: answers).refresh()
        #expect(answers.etags.withLock { $0.isEmpty })
    }

    @Test func usesOnlyMaterialsWhoseContentMatches() async {
        let body = Data("abc".utf8)
        let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        func fetch(_ sha: String) async -> Data? {
            await RemoteConfigRepository(
                url: "https://example.com/c.json", directory: directory(), context: context, downloader: Answers(.fresh(body, etag: nil))
            ).material(Material(id: "m", name: "星", url: "https://example.com/m.png", sha256: sha))
        }
        #expect(await fetch(hash) == body)
        #expect(await fetch(String(hash.reversed())) == nil)
    }

    @Test func feedbackContainsOnlyWhatWasShown() {
        let plain = Feedback(kind: .problem, text: "音が出ない", appVersion: "1.0.0", device: nil)
        #expect(plain.asText == "【不具合】\n音が出ない\n\n版 1.0.0")
        #expect(Feedback(kind: .request, text: "x", appVersion: "1", device: "iPhone12,3").asText.hasSuffix("版 1 / iPhone12,3"))
    }
}

struct ChatToolsTests {
    @Test func giftReceiversDoNotRingAfterTheGift() {
        let time = VirtualTime()
        let layer = Layer.Alert(id: "a", frame: .full, durationMs: 1_000)
        let queue = AlertQueue(clock: time) { layer }
        let run = time.launch { await queue.run() }
        queue.offer([
            .membershipGift(ChatEvent.MembershipGift(id: "g", publishedAtMs: 0, author: viewer, level: "", count: 2)),
            .membershipGiftReceived(ChatEvent.MembershipGiftReceived(id: "r", publishedAtMs: 0, author: viewer, level: "", giftEventId: "g")),
        ])
        time.runCurrent()
        #expect(queue.current.value?.event.id == "g")
        time.advance(ms: 1_500)
        #expect(queue.current.value == nil)
        run.cancel()
        time.runCurrent()
    }

    @Test func smallSupportIsSkippedWhenTheLayerAsksForMore() {
        let time = VirtualTime()
        let layer = Layer.Alert(id: "a", frame: .full, minTier: 4)
        let queue = AlertQueue(clock: time) { layer }
        let run = time.launch { await queue.run() }
        func paid(_ id: String, tier: Int) -> ChatEvent {
            .superChat(ChatEvent.SuperChat(
                id: id, publishedAtMs: 0, author: viewer, amount: ChatAmount(micros: 1, currency: "JPY", display: "￥1"), tier: tier, text: ""
            ))
        }
        queue.offer([paid("small", tier: 1), paid("big", tier: 5)])
        time.runCurrent()
        #expect(queue.current.value?.event.id == "big")
        run.cancel()
        time.runCurrent()
        #expect(queue.current.value == nil)
    }

    @Test func moderationChangesTheListOnlyWhenYouTubeAccepted() throws {
        let time = VirtualTime()
        let (api, hub) = (FakeLiveApi(), FakeChatHub())
        let moderation = Moderation(api: api, hub: hub, clock: time)
        hub.receive(text("1"), text("2", from: ChatAuthor(channelId: "c2", displayName: "ほか")))
        api.state.withLock { $0.nextError = .transient }
        #expect(try !time.run { await moderation.restrict(viewer, in: "chat", durationSec: 60) })
        #expect(hub.display.value.events.count == 2)
        #expect(moderation.restrictions.value.isEmpty)

        #expect(try time.run { await moderation.restrict(viewer, in: "chat", durationSec: 60) })
        #expect(hub.display.value.events.map(\.id) == ["2"])
        #expect(moderation.restrictions.value.count == 1)
        moderation.dropExpired()
        #expect(moderation.restrictions.value.count == 1)
        time.advance(ms: 61_000)
        moderation.dropExpired()
        #expect(moderation.restrictions.value.isEmpty)
    }

    @Test func releasesARestriction() throws {
        let time = VirtualTime()
        let api = FakeLiveApi()
        let moderation = Moderation(api: api, hub: FakeChatHub(), clock: time)
        #expect(try time.run { await moderation.restrict(viewer, in: "chat", durationSec: nil) })
        let restriction = try #require(moderation.restrictions.value.first)
        #expect(restriction.untilEpochMs == nil)
        #expect(try time.run { await moderation.release(restriction) })
        #expect(moderation.restrictions.value.isEmpty)
        #expect(api.state.withLock { $0.unbanned } == ["ban-c1"])
    }
}

struct SupportTests {
    @Test func theLockKeepsTheOrderEvenWhenCancelled() {
        let time = VirtualTime()
        let lock = AsyncLock()
        let seen = Mutex<[String]>([])
        let first = time.launch {
            await lock.withLock {
                try? await time.sleep(ms: 100)
                seen.withLock { $0.append("1") }
            }
        }
        time.runCurrent()
        let second = time.launch { await lock.withLock { seen.withLock { $0.append(Task.isCancelled ? "2x" : "2") } } }
        time.runCurrent()
        time.launch { await lock.withLock { seen.withLock { $0.append("3") } } }
        time.runCurrent()
        second.cancel()
        time.runCurrent()
        #expect(seen.withLock { $0 }.isEmpty)
        time.advance(ms: 100)
        #expect(seen.withLock { $0 } == ["1", "2x", "3"])
        _ = first
    }

    @Test func timesOut() throws {
        let time = VirtualTime()
        let slow = try time.run { () -> Int? in
            try? await withTimeout(ms: 100, clock: time) {
                try await time.sleep(ms: 1_000)
                return 1
            }
        }
        #expect(slow == nil)
        #expect(try time.run { try? await withTimeout(ms: 100, clock: time) { 1 } } == 1)
    }

    @Test func texts() {
        #expect(clockText(ms: 3_723_000) == "1:02:03")
        #expect(clockText(ms: 245_000) == "4:05")
        #expect(durationText(ms: 3_720_000) == "1時間2分")
        #expect(durationText(ms: 45_000) == "45秒")
        #expect(clipped("あいう", to: 3) == "あいう")
        // 絵文字は1つで何字分にもなる。途中では切らない。
        #expect(clipped("あ👨‍👩‍👧い", to: 8) == "あ")
        #expect(clipped("あ👨‍👩‍👧い", to: 9) == "あ👨‍👩‍👧")
        #expect(oneLine("朝の\n散歩", 100) == "朝の散歩")
        #expect(speedText(kbps: 6_120) == "6.1 Mbps")
        #expect(countText(1_234_567) == "1,234,567")
        #expect(countText(-1_000) == "-1,000")
        #expect(countText(12) == "12")
        #expect(sizeText(bytes: 1_500_000_000) == "1.5 GB")
        #expect(sizeText(bytes: 12_300_000) == "12 MB")
        #expect(dateTimeText(epochMs: 1_798_624_800_000, zone: TimeZone(identifier: "Asia/Tokyo")!) == "12月30日 19:00")
        for failure in StartFailure.allCases { #expect(!failure.guidance.body.isEmpty) }
    }
}

struct PlatformPlanTests {
    @Test func onlyVisibleWidgetsRunAndOnePageIsOpenedOnce() throws {
        func widget(_ id: String, _ url: String, visible: Bool = true, fps: Int = 15) -> Layer {
            .widget(Layer.Widget(id: id, frame: Frame(x: 0, y: 0, width: 0.5, height: 0.3), visible: visible, url: url, maxFps: fps))
        }
        #expect(WidgetPlan(scene: nil, qualityFps: 15).pages.isEmpty)
        #expect(WidgetPlan(scene: Scene(id: "s", name: "場面"), qualityFps: 15).pages.isEmpty)
        let scene = Scene(id: "s", name: "場面", layers: [
            widget("a", "https://a.example/key", fps: 5), widget("b", "https://a.example/key"), widget("c", "https://c.example/key", visible: false),
        ])
        let plan = WidgetPlan(scene: scene, qualityFps: 10)
        #expect(plan.pages.count == 1)
        let (page, target) = try #require(plan.pages.first)
        #expect(target.layerIds == ["a", "b"])
        #expect(target.fps == 10)
        #expect(target.pictureWidth == 540)
        #expect(!"\(page)".contains("example"))
        // 熱で止めても、ページは開いたままにする。
        #expect(WidgetPlan(scene: scene, qualityFps: 0).pages[page]?.fps == 0)
    }

    @Test func aStillWidgetIsReadLessOften() {
        var pace = WidgetPace()
        var elapsed = 0
        while elapsed < 2_000 { elapsed += pace.next(changed: false, fps: 10) }
        #expect(pace.next(changed: false, fps: 10) == 500)
        #expect(pace.next(changed: true, fps: 10) == 100)
        #expect(pace.next(changed: false, fps: 1) == 1_000)
    }

    @Test func theLockScreenShowsOnlyALiveBroadcast() {
        var status = LiveStatus()
        #expect(LockScreenState(status, startedAtEpochMs: 1) == nil)
        status.stage = .live
        status.micMuted = true
        status.publish = .reconnecting(lostAtMs: 0, attempt: 1, nextAttemptAtMs: nil, cause: .network)
        #expect(LockScreenState(status, startedAtEpochMs: 1) == LockScreenState(startedAtEpochMs: 1, reconnecting: true, micMuted: true))
    }
}
