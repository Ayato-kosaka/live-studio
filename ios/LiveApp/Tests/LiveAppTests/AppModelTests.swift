import Foundation
import LiveCore
import LiveMediaCore
import LiveStore
import LiveStream
import LiveStreamTesting
import Synchronization
import Testing
@testable import LiveApp

/// 仮の部品と、本物の時計・並行処理で組んだ画面の側1つ。
@MainActor
final class ModelApp {
    let parts: FakeParts
    let device = FakeDevice()
    let host = FakeHost()
    let vault = MemoryVault()
    let login = FakeSignIn()
    let finder = FakeFinder()
    let directory: URL
    let model: AppModel

    init(signIn: Bool = false, publicChat: Bool = false, companion: Bool = false, consented: Bool = true, directory: URL? = nil) async {
        let place = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("liveapp-\(UUID().uuidString)")
        self.directory = place
        parts = FakeParts(clock: SystemLiveClock(), signIn: signIn, capabilities: FakeEngine.able)
        let settings = SettingsStore(directory: place)
        // 同意そのものの試験でなければ、同意は済んでいる。
        if consented { _ = await settings.save { $0.consentVersion = .max } }
        let scenes = SceneRepository(store: FakeSceneStore())
        let keys = StreamKeyStore(vault: vault)
        let files = LiveFiles(place)
        let studio = Studio(directory: place, assets: files.assets, vault: vault, nowMs: parts.clock.epochMs())
        let assets = AssetLibrary(directory: files.assets, studio: studio, clock: parts.clock)
        let context = RemoteContext(appVersion: "1.0.0", deviceModel: "iPhone12,3", osMajor: 18)
        let remote = RemoteConfigRepository(url: "", directory: place, context: context, downloader: NoNetwork())
        let app = AppInfo(version: "1.0.0", build: 1, deviceModel: "iPhone12,3", osVersion: "iOS 18.0")
        let history = HistoryStore(directory: place, recordings: files.recordings, app: app, clock: parts.clock)
        let controller = LiveController(
            parts: parts, device: device, settings: settings, scenes: scenes, keys: keys, assets: assets,
            history: history, broadcasts: MadeBroadcasts(directory: place, parts: parts), remote: remote.config, host: host, app: app,
            recordingDirectory: files.recordings
        )
        await controller.start()
        model = AppModel(AppServices(
            parts: parts, controller: controller, device: device, settings: settings, scenes: scenes, keys: keys, assets: assets,
            history: history, remote: remote, feedback: FeedbackSender(url: "", transport: URLSessionTransport(clock: parts.clock)), app: app,
            legal: ModelApp.legal, storage: LocalStorage(files: files, history: history, studio: studio, vault: vault), signIn: signIn ? login : nil, publicLives: publicChat ? finder : nil,
            companion: !companion ? nil : CompanionNetwork(
                listener: { FreePortListener() }, channels: PosixChannel.Factory(), ciphers: TestCiphers(), address: { "127.0.0.1" }
            )
        ))
    }

    /// アプリに入るのと同じもの。
    nonisolated static let legal = try! Legal(contentsOf: repository.appendingPathComponent("legal/legal.json"))
    nonisolated static var repository: URL { (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() } }

    /// 裏の仕事が届くまで待つ。5秒で諦める。
    func until(_ what: Comment, _ condition: () -> Bool, at location: SourceLocation = #_sourceLocation) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record(what, sourceLocation: location)
    }

    func end() async {
        model.close()
        await model.services.controller.close()
    }
}

/// 並べて走る試験どうしで番号がぶつからないように、いつも空いている番号で待ち受ける。
final class FreePortListener: ByteListener {
    private let real = PosixByteListener()
    func start(port: Int, onAccept: @escaping @Sendable (any ByteChannel) -> Void) async throws -> Int { try await real.start(port: 0, onAccept: onAccept) }
    func waitUntilStopped() async { await real.waitUntilStopped() }
    func close() { real.close() }
}

final class FakeSignIn: SignIn {
    let source = StateSource(AuthState.signedOut)
    let next = Mutex(SignInOutcome.done)
    let choosing = Mutex<[Bool]>([])
    var state: StateValue<AuthState> { source.state }

    func signIn(choosingAccount: Bool) async -> SignInOutcome {
        choosing.withLock { $0.append(choosingAccount) }
        let outcome = next.withLock { $0 }
        if outcome == .done { source.send(.signedIn) }
        return outcome
    }

    func signOut() async { source.send(.signedOut) }
}

final class FakeFinder: PublicLiveFinder {
    let next = Mutex<Result<PublicLive, LiveApiError>>(.success(PublicLive(videoId: "v", title: "公開の配信", liveChatId: "public")))
    func find(_ urlOrId: String) async throws -> PublicLive { try next.withLock { $0 }.get() }
}

@MainActor
struct AppModelTests {
    /// 起動 → 設定 → 開始 → 終了 → まとめ。
    @Test func fromFirstLaunchToTheRecap() async throws {
        let app = await ModelApp()
        let model = app.model
        #expect(!model.canStart)
        #expect(!model.start())
        #expect(await !model.saveStreamKey("だめな形"))
        #expect(await model.saveStreamKey(" abcd-efgh-1234 "))
        #expect(model.canStart)
        model.openPreview()
        #expect(model.start())
        await app.until("始まらない") { model.status.stage == .live }
        model.toggleMute()
        await app.until("消音にならない") { model.status.micMuted }
        model.end(completeBroadcast: true)
        await app.until("まとめが開かない") { if case .recap? = model.path.last { true } else { false } }
        #expect(model.path.count == 1)
        await app.until("終わらない") { model.status.stage == .preparing && model.status.finishedRecapId == nil }
        let recap = try #require(model.recaps.first)
        #expect(await model.exportRecord(recap) != nil)
        model.deleteRecap(recap)
        #expect(model.path.isEmpty)
        await app.until("消えない") { model.recaps.isEmpty }
        await app.end()
    }

    /// 画質を変えたら、選んだ画質で映りを開き直す。前に出ていないあいだは、カメラを開かない。
    @Test func changingTheQualityReopensThePreview() async {
        let app = await ModelApp()
        let model = app.model
        model.setQuality(resolution: .p720, fps: 30)
        await app.until("残らない") { model.services.settings.value.quality.resolution == .p720 }
        #expect(app.parts.fakeEngine.told.withLock(\.prepared).isEmpty)
        model.openPreview()
        await app.until("開かない") { app.parts.fakeEngine.told.withLock(\.prepared).last?.quality.resolution == .p720 }
        model.setOrientation(.landscape)
        await app.until("開き直さない") { app.parts.fakeEngine.told.withLock(\.prepared).last?.orientation == .landscape }
        await app.end()
    }

    /// 「補正前を見る」のあとに同じおすすめを押し直したら、保存した値が同じでも、映像に補正が戻る。
    @Test func choosingTheSameEffectsAgainEndsTheComparison() async throws {
        let app = await ModelApp()
        let chosen = try EffectSettings(smoothing: 0.5)
        app.model.setEffects(chosen)
        await app.until("補正が映像に出る") { app.parts.fakeEngine.told.withLock { $0.effects } == chosen }
        app.model.showEffects(EffectSettings())
        await app.until("補正前が見える") { app.parts.fakeEngine.told.withLock { $0.effects } == EffectSettings() }
        app.model.setEffects(chosen)
        await app.until("補正が戻る") { app.parts.fakeEngine.told.withLock { $0.effects } == chosen }
    }

    /// 元の顔は手元にだけ出す。映像に渡している補正は変えない。
    @Test func theOriginalFaceIsOnlyShownHere() async throws {
        let app = await ModelApp()
        let chosen = try EffectSettings(smoothing: 0.5)
        app.model.setEffects(chosen)
        app.model.showOriginal(0.5)
        await app.until("半分だけ見える") { app.parts.fakeEngine.told.withLock { $0.original } == 0.5 }
        #expect(app.parts.fakeEngine.told.withLock { $0.effects } == chosen)
        app.model.showOriginal(0)
        await app.until("元に戻る") { app.parts.fakeEngine.told.withLock { $0.original } == 0 }
        await app.end()
    }

    @Test func accountNeedsATitleAndTheKidsAnswer() async {
        let app = await ModelApp(signIn: true)
        let model = app.model
        #expect(model.destination == .account)
        model.signIn()
        await app.until("チャンネルが読めない") { model.account.channel != nil && !model.account.loading }
        #expect(!model.canStart)
        await model.save {
            $0.title = " 朝の散歩 "
            $0.madeForKids = false
        }
        #expect(model.start())
        await app.until("始まらない") { model.status.stage == .live }
        #expect(app.parts.fakeApi?.broadcasts.first?.title == "朝の散歩")
        await app.until("コメントを読み始めない") { app.parts.fakeChat?.started.withLock { $0.count } == 1 }
        #expect(model.isReadingChat)
        await app.end()
    }

    @Test func signInResultsAreTold() async {
        let app = await ModelApp(signIn: true)
        app.login.next.withLock { $0 = .cancelled }
        app.model.signIn()
        await app.until("知らせが出ない") { app.model.message == "ログインしていません" }
        app.login.next.withLock { $0 = .failed }
        app.model.signIn(switching: true)
        await app.until("知らせが出ない") { app.model.message == "ログインできませんでした" }
        #expect(app.login.choosing.withLock { $0 } == [false, true])
        app.model.messageShown("ログインしていません")
        #expect(app.model.message == "ログインできませんでした", "前の知らせの時間切れで、新しい知らせを消さない")
        await app.end()
    }

    @Test func aProblemWithYouTubeSaysWhatToDo() async {
        let app = await ModelApp(signIn: true)
        app.parts.fakeApi?.state.withLock { $0.nextError = .quotaExceeded }
        app.model.signIn()
        await app.until("知らせが出ない") { app.model.account.problem?.contains("配信キーなら配信できます") == true }
        await app.end()
    }

    /// 続けて押しても、押した順に効く。
    @Test func ordersArriveInTheOrderTheyWerePressed() async {
        let app = await ModelApp()
        _ = await app.model.saveStreamKey("abcd-efgh-1234")
        _ = app.model.start()
        await app.until("始まらない") { app.model.status.stage == .live }
        for zoom in stride(from: Float(1), through: 6, by: 0.05) { app.model.setZoom(zoom) }
        // 途中では通らない値にする。
        app.model.setZoom(2.52)
        await app.until("最後の値にならない") { app.model.status.camera.zoom == 2.52 }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(app.model.status.camera.zoom == 2.52)
        await app.end()
    }

    @Test func pinningShowsTheCommentOnTheVideo() async throws {
        let app = await ModelApp(signIn: true)
        let model = app.model
        let chat = try #require(app.parts.fakeChat)
        chat.receive(.text(ChatEvent.Text(id: "1", publishedAtMs: 0, author: ChatAuthor(channelId: "c", displayName: "人"), text: "こんにちは")))
        await app.until("コメントが届かない") { model.comments.count == 1 }
        #expect(model.scenes.active?.pinnedComment == nil)
        model.pin(model.comments[0])
        await app.until("置き場所ができない") { model.scenes.active?.pinnedComment != nil }
        await app.until("映像に出ない") { app.parts.fakeEngine.told.withLock { $0.overlay.pinnedComment?.id } == "1" }
        model.unpin()
        await app.until("外れない") { model.pinned == nil }
        await app.end()
    }

    @Test func sendingKeepsTheTextWhenItFails() async {
        let app = await ModelApp(signIn: true)
        #expect(await !app.model.send("配信していない"))
        app.model.signIn()
        await app.model.save {
            $0.title = "題"
            $0.madeForKids = false
        }
        await app.until("ログインできない") { app.model.canStart && !app.model.account.loading && app.model.account.channel != nil }
        _ = app.model.start()
        await app.until("始まらない") { app.model.status.stage == .live && app.model.status.broadcast?.status == .live }
        app.parts.fakeApi?.state.withLock { $0.nextError = .transient }
        #expect(await !app.model.send("a"))
        #expect(app.model.message == "送れませんでした")
        #expect(await app.model.send("b"))
        #expect(app.parts.fakeApi?.state.withLock { $0.sent } == ["b"])
        await app.end()
    }

    @Test func editingDoesNotTouchTheSceneUntilSaved() async throws {
        let app = await ModelApp()
        let model = app.model
        model.edit(try #require(model.scenes.active))
        #expect(model.path == [.sceneEditor])
        let added = model.draft?.add(NewLayers.text("題")) == true
        #expect(added)
        #expect(model.scenes.active?.layers.count == 1)
        model.saveDraft()
        #expect(model.path.isEmpty)
        await app.until("保存されない") { model.scenes.active?.layers.count == 2 }
        await app.end()
    }

    /// 上限を超える線は、前の線を消さずに断る。
    @Test func tooManyStrokesAreRefused() throws {
        var scene = Scene(id: "s", name: "場面")
        let stroke = Stroke(points: [0, 0, 1, 1])
        for _ in 0..<SceneCodec.maxStrokes { scene = try scene.drawing(stroke) }
        #expect(throws: (any Error).self) { try scene.drawing(stroke) }
        #expect(throws: (any Error).self) {
            try Scene(id: "s", name: "場面").drawing(Stroke(points: Array(repeating: 0.5, count: SceneCodec.maxStrokePoints * 2 + 2)))
        }
    }

    @Test func drawingAddsUndoesAndClears() async {
        let app = await ModelApp()
        let model = app.model
        for n in 0..<3 { model.draw(Stroke(points: [0, 0, Float(n) / 10, 1], color: "#FFFFFFFF", width: 0.01)) }
        await app.until("描けない") { model.scenes.active?.drawing?.strokes.count == 3 }
        model.undoStroke()
        await app.until("戻らない") { model.scenes.active?.drawing?.strokes.count == 2 }
        model.clearDrawing()
        await app.until("消えない") { model.scenes.active?.drawing?.strokes.isEmpty == true }
        await app.end()
    }

    @Test func deletingAnAssetRemovesItEverywhere() async throws {
        let app = await ModelApp()
        let model = app.model
        let image = try #require(await model.addAsset(data: Data([1]), name: "ロゴ", kind: .image, fileExtension: "png"))
        let song = try #require(await model.addAsset(data: Data([1]), name: "曲", kind: .audio, fileExtension: "m4a"))
        model.changeScenes { try $0.changingActive { scene in
            try scene.addingLayer(NewLayers.image(image.id, ratio: 1, .portrait)).addingLayer(NewLayers.playlist([image.id, song.id], .portrait))
        } }
        model.addBgm(song.id)
        await app.until("置けない") { model.scenes.active?.layers.count == 3 && model.settings.bgm != nil }
        #expect(model.users(ofAsset: song.id) == ["「カメラだけ」", "BGM"])
        model.deleteAsset(image.id)
        await app.until("消えない") { model.assets.count == 1 }
        #expect(model.scenes.active?.layers.count == 2)
        model.deleteAsset(song.id)
        await app.until("消えない") { model.assets.isEmpty }
        #expect(model.settings.bgm == nil)
        #expect(model.scenes.active?.layers.count == 1)
        await app.end()
    }

    @Test func reservationsCanBeMadeStartedAndCancelled() async throws {
        let app = await ModelApp(signIn: true)
        let model = app.model
        model.signIn()
        await app.until("チャンネルが読めない") { model.account.channel != nil && !model.account.loading }
        await model.save { $0.madeForKids = false }
        #expect(await model.reserve(title: "あした", at: Date(timeIntervalSinceNow: 3_600)))
        #expect(await model.reserve(title: "あさって", at: Date(timeIntervalSinceNow: 90_000)))
        #expect(await !model.reserve(title: "  ", at: Date()))
        let first = try #require(model.account.upcoming.first { $0.title == "あした" })
        model.cancelReservation(try #require(model.account.upcoming.first { $0.title == "あさって" }))
        await app.until("消えない") { model.account.upcoming.count == 1 }
        model.start(first)
        await app.until("始まらない") { model.status.stage == .live }
        #expect(model.status.broadcast?.id == first.id)
        await app.end()
    }

    @Test func moderatorsAreAddedAndRemoved() async throws {
        let app = await ModelApp(signIn: true)
        let model = app.model
        model.signIn()
        await model.save {
            $0.title = "題"
            $0.madeForKids = false
        }
        await app.until("ログインできない") { model.canStart }
        _ = model.start()
        await app.until("始まらない") { model.status.stage == .live }
        await model.loadModerators()
        #expect(model.moderators == [])
        model.addModerator(ChatAuthor(channelId: "c", displayName: "人"))
        await app.until("足せない") { model.moderators?.count == 1 }
        model.removeModerator(try #require(model.moderators?.first))
        await app.until("外せない") { model.moderators?.isEmpty == true }
        await app.end()
    }

    @Test func theThumbnailReplacesTheOldOne() async {
        let app = await ModelApp()
        await app.model.setThumbnail(jpeg: Data([1, 2, 3, 4]))
        let first = app.model.settings.thumbnailAssetId
        #expect(first != nil)
        await app.model.setThumbnail(jpeg: Data([5, 6, 7, 8]))
        await app.until("古いものが残る") { app.model.assets.count == 1 && app.model.assets[0].id != first }
        await app.model.setThumbnail(jpeg: nil)
        await app.until("消えない") { app.model.assets.isEmpty }
        #expect(app.model.settings.thumbnailAssetId == nil)
        await app.end()
    }

    @Test func readsAPublicChatByItsAddress() async {
        let app = await ModelApp(signIn: true, publicChat: true)
        app.finder.next.withLock { $0 = .failure(LiveApiError(.notFound)) }
        #expect(await app.model.readPublicChat("x") == "公開の配信が見つかりません。")
        app.finder.next.withLock { $0 = .success(PublicLive(videoId: "v", title: "公開の配信", liveChatId: "public")) }
        #expect(await app.model.readPublicChat("x") == nil)
        await app.until("読み始めない") { app.parts.fakeChat?.started.withLock { $0 } == ["public"] }
        app.model.stopPublicChat()
        await app.until("やめない") { app.model.status.publicLive == nil }
        await app.end()
    }

    @Test func theExternalCameraListensOnlyWhileItIsOn() async {
        let app = await ModelApp()
        #expect(app.parts.fakeEngine.told.withLock { $0.externalKey } == nil)
        await app.model.save { $0.externalCamera = true }
        await app.until("待ち受けない") { app.parts.fakeEngine.told.withLock { $0.externalKey != nil } }
        let first = app.model.externalCameraKey
        #expect(app.parts.fakeEngine.told.withLock { $0.externalKey?.value } == first)
        app.model.renewExternalCameraKey()
        await app.until("変わらない") { app.parts.fakeEngine.told.withLock { $0.externalKey.map { $0.value != first } ?? false } }
        await app.model.save { $0.externalCamera = false }
        await app.until("閉じない") { app.parts.fakeEngine.told.withLock { $0.externalKey } == nil }
        await app.end()
    }
}

struct PictureBoardTests {
    private final class Painter: PicturePainter {
        let painted = Mutex<[PictureRequest]>([])
        func paint(_ request: PictureRequest) -> LayerPicture? {
            painted.withLock { $0.append(request) }
            return try? LayerPicture(width: 2, height: 2, bgra: Data(count: 16))
        }
    }

    private func comment(_ id: String) -> ChatEvent {
        .text(ChatEvent.Text(id: id, publishedAtMs: 0, author: ChatAuthor(channelId: "c", displayName: "人"), text: id))
    }

    @Test func paintsOnlyWhatChanged() throws {
        let engine = FakeEngine(clock: SystemLiveClock())
        let painter = Painter()
        let board = PictureBoard(engine: engine, painter: painter)
        func count() -> Int { painter.painted.withLock { $0.count } }
        let scene = try Scene(id: "s", name: "場面").addingLayer(NewLayers.qr("https://example.com", .portrait))
        board.show(PictureInput(scene: scene))
        board.show(PictureInput(scene: scene, comments: [comment("1")]))
        #expect(count() == 1, "コメントを置いていない場面では、届いても何もしない")

        let flowing = try scene.addingLayer(NewLayers.comments(.portrait))
        board.show(PictureInput(scene: flowing))
        #expect(count() == 1)
        board.show(PictureInput(scene: flowing, comments: [comment("1")]))
        board.show(PictureInput(scene: flowing, comments: [comment("1")]))
        #expect(count() == 2)
        board.show(PictureInput(scene: flowing))
        #expect(engine.told.withLock { $0.pictures.count } == 1, "コメントが消えたら、絵も消す")

        // 位置だけを動かしても描き直さない。大きさを変えたら描き直す。
        let id = try #require(scene.layers.last?.id)
        board.show(PictureInput(scene: scene.movingLayer(id, dx: 0.1, dy: 0)))
        #expect(count() == 2)
        board.show(PictureInput(scene: scene.scalingLayer(id, by: 0.5)))
        #expect(count() == 3)
        // 外して戻したら、また渡す。
        board.show(PictureInput(scene: Scene(id: "s", name: "場面")))
        board.show(PictureInput(scene: scene))
        #expect(count() == 4)
    }

    @Test func picturesAreNeverLargerThanTheScreen() throws {
        var scene = try Scene(id: "s", name: "場面").addingLayer(NewLayers.drawing())
        scene = scene.changing(scene.drawing?.id) { layer in
            guard case .drawing(var drawing) = layer else { return }
            drawing.strokes = [Stroke(points: [0, 0], color: "#FFFFFFFF", width: 0.01)]
            drawing.frame = Frame(x: 0, y: 0, width: 1.5, height: 1.5)
            layer = .drawing(drawing)
        }
        let request = try #require(PictureBoard.requests(PictureInput(scene: scene)).first)
        #expect(request.width == 1_080 && request.height == 1_920)
    }
}

struct SignInTests {
    @Test func callbackSchemeComesFromTheClientId() {
        #expect(GoogleSignIn.callbackScheme("123-abc.apps.googleusercontent.com") == "com.googleusercontent.apps.123-abc")
        #expect(GoogleSignIn.callbackScheme("") == nil)
        #expect(GoogleSignIn.callbackScheme(".apps.googleusercontent.com") == nil)
        #expect(GoogleSignIn.callbackScheme("something-else") == nil)
    }
}
