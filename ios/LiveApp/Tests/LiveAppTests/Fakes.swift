import Foundation
import LiveCore
import LiveCoreTesting
import LiveMediaCore
import LiveStore
import LiveStream
import Synchronization
@testable import LiveApp

final class FakePersonalizer: Personalizer {
    /// 返す提案。nil なら利用者の設定のまま。
    let suggestion = Mutex<StartSuggestion?>(nil)

    func suggest(profile: StreamProfile, context: StartContext) -> StartSuggestion {
        suggestion.withLock { $0 } ?? StartSuggestion(config: (try? QualityConfig(target: context.userTarget)) ?? QualityConfig())
    }

    func learn(profile: StreamProfile, outcome: SessionOutcome) -> StreamProfile {
        guard profile.enabled else { return profile }
        return StreamProfile(enabled: true, outcomes: [outcome] + profile.outcomes)
    }
}

final class FakeProfileStore: ProfileStore {
    let profile = Mutex(StreamProfile())
    /// 端末の空きが無い。
    let full = Mutex(false)

    func load() async -> StreamProfile { profile.withLock { $0 } }

    func save(_ profile: StreamProfile) async throws {
        if full.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        self.profile.withLock { $0 = profile }
    }

    func reset() async throws { profile.withLock { $0 = StreamProfile(enabled: $0.enabled) } }
}

final class FakeSceneStore: SceneStore {
    private let saved = Mutex<SceneCollection?>(nil)

    func load() async -> SceneCollection { saved.withLock { $0 } ?? StudioSceneStore.initial }
    func save(_ collection: SceneCollection) async throws { saved.withLock { $0 = collection } }
}

final class FakeSessionLog: SessionLog {
    let header: SessionHeader
    let samples = Mutex<[MetricSample]>([])
    let marks = Mutex<[SessionMark]>([])
    var isHealthy: Bool { true }

    init(_ header: SessionHeader) { self.header = header }

    func append(_ sample: MetricSample) { samples.withLock { $0.append(sample) } }
    func mark(_ mark: SessionMark) { marks.withLock { $0.append(mark) } }
    var kinds: [MarkKind] { marks.withLock { $0.map(\.kind) } }

    /// `SessionSummary` は記録からしか作れないので、同じ形の JSON から作る。
    private struct Summary: Encodable {
        let header: SessionHeader
        let durationMs: Int64
        let sampleCount: Int
        let averageKbps: Int
        var averageFps: Float = 30
        let disconnects: Int
        var disconnectedMs = 0
        var droppedByEncoder = 0
        var droppedByNetwork = 0
        var chatReceived = 0
    }

    func summary() async -> SessionSummary {
        let (samples, marks) = (samples.withLock { $0 }, marks.withLock { $0 })
        let summary = Summary(
            header: header, durationMs: max(samples.last?.atMs ?? 0, marks.last?.atMs ?? 0), sampleCount: samples.count,
            averageKbps: samples.isEmpty ? 0 : samples.map(\.sentKbps).reduce(0, +) / samples.count,
            disconnects: marks.count { $0.kind == .disconnected }
        )
        return try! LiveCasterJSON.decode(SessionSummary.self, from: LiveCasterJSON.encode(summary))
    }

    func finish() async -> SessionSummary { await summary() }
    func export(to file: URL) async throws { try LiveCasterJSON.encode(await summary()).write(to: file) }
}

final class FakeSessionLogs: SessionLogs {
    let logs = Mutex<[String: FakeSessionLog]>([:])
    var all: [FakeSessionLog] { logs.withLock { Array($0.values) } }

    func create(_ header: SessionHeader) async throws -> any SessionLog {
        let log = FakeSessionLog(header)
        logs.withLock { $0[header.sessionId] = log }
        return log
    }

    func summary(_ sessionId: String) async -> SessionSummary? { await logs.withLock { $0[sessionId] }?.summary() }

    func export(_ sessionId: String, to file: URL) async throws {
        guard let log = logs.withLock({ $0[sessionId] }) else { throw CocoaError(.fileNoSuchFile) }
        try await log.export(to: file)
    }

    func delete(_ sessionId: String) async { logs.withLock { _ = $0.removeValue(forKey: sessionId) } }

    /// 数を消すように頼まれた、いちばん新しい時刻。
    let forgottenBefore = Mutex<Int64?>(nil)

    func forgetYouTube(startedBeforeEpochMs: Int64, startedAfterEpochMs: Int64) async { forgottenBefore.withLock { $0 = startedBeforeEpochMs } }

    /// 数を消すように、番号で頼まれた回。
    let forgotten = Mutex<[String]>([])

    func forgetYouTube(_ sessionId: String) async { forgotten.withLock { $0.append(sessionId) } }
}

final class FakeLiveApi: LiveApi {
    struct State {
        var broadcasts: [String: Broadcast] = [:]
        var sent: [String] = []
        var banned: [String] = []
        var unbanned: [String] = []
        var deleted: [String] = []
        /// 次の要求を失敗させる。
        var nextError: LiveApiError.Kind?
        /// 枠を作る直前に起きること。
        var beforeCreate: @Sendable () throws -> Void = {}
        /// 枠ができてから、返事が届くまでに起きること。
        var whileCreating: @Sendable () async -> Void = {}
        /// チャンネルを頼んでから、返事が届くまでに起きること。
        var whileReadingChannel: @Sendable () async -> Void = {}
        var viewers: Int64?
    }

    let state = Mutex(State())
    var broadcasts: [Broadcast] { state.withLock { Array($0.broadcasts.values) } }

    @discardableResult
    func put(_ broadcast: Broadcast) -> Broadcast {
        state.withLock { $0.broadcasts[broadcast.id] = broadcast }
        return broadcast
    }

    private func failIfAsked() throws {
        let error = state.withLock { state in
            defer { state.nextError = nil }
            return state.nextError
        }
        if let error { throw LiveApiError(error) }
    }

    private func change(_ id: String, _ change: (Broadcast) -> Broadcast) async throws -> Broadcast {
        put(change(try await broadcast(id: id)))
    }

    func myChannel() async throws -> MyChannel {
        try failIfAsked()
        await state.withLock { $0.whileReadingChannel }()
        return MyChannel(id: "UC-test", title: "テストのチャンネル")
    }

    func activeBroadcasts() async throws -> [Broadcast] { broadcasts.filter { $0.status == .live } }
    func upcomingBroadcasts() async throws -> [Broadcast] { broadcasts.filter { $0.status == .ready } }

    func broadcast(id: String) async throws -> Broadcast {
        try failIfAsked()
        guard let found = state.withLock({ $0.broadcasts[id] }) else { throw LiveApiError(.notFound) }
        return found
    }

    func createBroadcast(_ request: NewBroadcast) async throws -> Broadcast {
        try state.withLock { $0.beforeCreate }()
        try failIfAsked()
        let number = broadcasts.count + 1
        let made = put(Broadcast(id: "broadcast-\(number)", title: request.title, privacy: request.privacy, status: .ready, liveChatId: "chat-\(number)"))
        await state.withLock { $0.whileCreating }()
        return made
    }

    func updateBroadcast(id: String, title: String?, privacy: Privacy?) async throws -> Broadcast {
        try await change(id) { $0.with(title: title, privacy: privacy) }
    }

    func disableAutoStop(id: String) async throws -> Broadcast { try await change(id) { $0.with(autoStop: false) } }
    func reusableStream() async throws -> IngestStream { try await stream(id: "stream-1") }

    func stream(id: String) async throws -> IngestStream {
        IngestStream(id: id, rtmpsUrl: PublishTarget.youtubeRTMPS, streamKey: Secret("fake-stream-key"), status: .active)
    }

    func bind(broadcastId: String, streamId: String) async throws -> Broadcast { try await change(broadcastId) { $0.with(stream: streamId) } }
    func goLive(broadcastId: String) async throws -> Broadcast { try await change(broadcastId) { $0.with(status: .live) } }
    func complete(broadcastId: String) async throws -> Broadcast { try await change(broadcastId) { $0.with(status: .complete) } }
    func concurrentViewers(broadcastId: String) async throws -> Int64? { state.withLock { $0.viewers } }

    func sendChat(liveChatId: String, text: String) async throws {
        try failIfAsked()
        state.withLock { $0.sent.append(text) }
    }

    func deleteChat(messageId: String) async throws {
        try failIfAsked()
        state.withLock { $0.deleted.append(messageId) }
    }

    func ban(liveChatId: String, channelId: String, durationSec: Int64?) async throws -> String {
        try failIfAsked()
        state.withLock { $0.banned.append(channelId) }
        return "ban-\(channelId)"
    }

    func unban(banId: String) async throws {
        try failIfAsked()
        state.withLock { $0.unbanned.append(banId) }
    }
}

extension Broadcast {
    func with(title: String? = nil, privacy: Privacy? = nil, status: BroadcastStatus? = nil, stream: String? = nil, autoStop: Bool? = nil) -> Broadcast {
        Broadcast(
            id: id, title: title ?? self.title, privacy: privacy ?? self.privacy, status: status ?? self.status,
            boundStreamId: stream ?? boundStreamId, liveChatId: liveChatId, scheduledStartMs: scheduledStartMs,
            actualStartMs: actualStartMs, autoStop: autoStop ?? self.autoStop
        )
    }
}

/// 待たずに、コメントを1件返すだけの取得口。窓口は本物（`DefaultChatHub`）を使う。
final class FakeChatHub: ChatHub {
    private let stateSource = StateSource(ChatHubState())
    private let displaySource = StateSource(ChatDisplay())
    private let pinnedSource = StateSource<ChatEvent?>(nil)
    private let readers = Mutex<[AsyncStream<ChatBatch>.Continuation]>([])
    let started = Mutex<[String]>([])

    var state: StateValue<ChatHubState> { stateSource.state }
    var display: StateValue<ChatDisplay> { displaySource.state }
    var pinned: StateValue<ChatEvent?> { pinnedSource.state }

    func batches(subscriber: String) -> ChatBatches {
        let (stream, continuation) = AsyncStream.makeStream(of: ChatBatch.self)
        readers.withLock { $0.append(continuation) }
        let iterator = Reader(stream)
        return ChatBatches { await iterator.next() }
    }

    private actor Reader {
        private let stream: AsyncStream<ChatBatch>
        private var waiting: [ChatBatch] = []
        init(_ stream: AsyncStream<ChatBatch>) { self.stream = stream }
        func next() async -> ChatBatch? {
            for await batch in stream { return batch }
            return nil
        }
    }

    /// 前の回までに受け取った分として渡されたもの。
    let earlier = Mutex(EarlierSupport())

    func start(liveChatId: String, earlier: EarlierSupport) {
        self.earlier.withLock { $0 = earlier }
        started.withLock { $0.append(liveChatId) }
        connection(.live)
    }

    func stop() { connection(.stopped) }

    func connection(_ connection: ChatConnection) {
        var next = state.value
        next.connection = connection
        stateSource.send(next)
    }

    func receive(_ events: ChatEvent...) {
        readers.withLock { $0.forEach { $0.yield(ChatBatch(events: events)) } }
        displaySource.send(ChatDisplay(events: display.value.events + events))
    }

    func pin(eventId: String) -> Bool {
        guard let event = display.value.events.first(where: { $0.id == eventId }) else { return false }
        pinnedSource.send(event)
        return true
    }

    func unpin() { pinnedSource.send(nil) }

    func removeLocally(eventId: String) {
        displaySource.send(ChatDisplay(events: display.value.events.filter { $0.id != eventId }))
        if pinned.value?.id == eventId { unpin() }
    }

    private let hiddenSource = StateSource<[ChatAuthor]>([])
    var hidden: StateValue<[ChatAuthor]> { hiddenSource.state }

    func hideAuthor(_ author: ChatAuthor) {
        hiddenSource.send([author] + hidden.value.filter { $0.channelId != author.channelId })
        removeAuthorLocally(channelId: author.channelId)
    }

    func showAuthor(channelId: String) { hiddenSource.send(hidden.value.filter { $0.channelId != channelId }) }

    func removeAuthorLocally(channelId: String) {
        displaySource.send(ChatDisplay(events: display.value.events.filter { $0.author?.channelId != channelId }))
        if pinned.value?.author?.channelId == channelId { unpin() }
    }
}

final class FakeHost: LiveHost {
    let allowed = Mutex(true)
    let running = StateSource(false)

    func enter() async -> Bool {
        guard allowed.withLock({ $0 }) else { return false }
        running.send(true)
        return true
    }

    func leave() async { running.send(false) }
}

final class FakeDevice: DeviceMonitor {
    let stateSource: StateSource<DeviceState>
    private let listeners = Mutex<[AsyncStream<Void>.Continuation]>([])
    let permitted = Mutex(true)
    var state: StateValue<DeviceState> { stateSource.state }

    init() {
        var state = DeviceState()
        state.online = true
        state.network = .wifi
        state.thermal = ThermalStatus.none
        state.batteryPercent = 80
        stateSource = StateSource(state)
    }

    func change(_ change: (inout DeviceState) -> Void) {
        var next = state.value
        change(&next)
        stateSource.send(next)
    }

    func networkChanges() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        listeners.withLock { $0.append(continuation) }
        return stream
    }

    func changeNetwork() { listeners.withLock { $0.forEach { $0.yield() } } }
    func hasCameraAndMicrophone() -> Bool { permitted.withLock { $0 } }
    func processLoad() -> ProcessLoad { ProcessLoad(cpuPercent: 20, memoryMb: 200) }
}

final class MemoryVault: SecretVault {
    private let items = Mutex<[String: Data]>([:])
    /// 書けない端末。
    let broken = Mutex(false)

    var isEmpty: Bool { items.withLock { $0.isEmpty } }

    func read(_ name: String) -> Data? { items.withLock { $0[name] } }

    func write(_ data: Data, name: String) -> Bool {
        if broken.withLock({ $0 }) { return false }
        items.withLock { $0[name] = data }
        return true
    }

    func delete(_ name: String) { items.withLock { _ = $0.removeValue(forKey: name) } }
}

final class FakeStudio: StudioApi {
    struct State {
        var applied: [String] = []
        /// これが入っている操作は断る。
        var refused: Set<String> = []
        var ads: AdStatus?
        var moderators: [Moderator] = []
        var statistics = LiveStatistics(viewers: nil, likes: nil)
        var past: [Broadcast] = []
    }

    let state = Mutex(State())
    var applied: [String] { state.withLock { $0.applied } }

    private func note(_ name: String) throws {
        try state.withLock { state in
            if state.refused.contains(name) { throw LiveApiError(.forbidden) }
            state.applied.append(name)
        }
    }

    func categories(region: String, language: String) async throws -> [VideoCategory] { [VideoCategory(id: "19", title: "旅行")] }
    func applyDetails(broadcastId: String, description: String, categoryId: String?) async throws { try note("details") }
    func applyPlayback(broadcastId: String, latency: Latency, dvr: Bool) async throws { try note("playback") }
    func setThumbnail(broadcastId: String, image: ThumbnailImage) async throws { try note("thumbnail") }
    private let live: FakeLiveApi

    init(_ live: FakeLiveApi) { self.live = live }

    func deleteBroadcast(id: String) async throws {
        try state.withLock { if $0.refused.contains("delete") { throw LiveApiError(.transient) } }
        try note("delete \(id)")
        live.state.withLock { _ = $0.broadcasts.removeValue(forKey: id) }
    }
    func ads(broadcastId: String) async throws -> AdStatus? { state.withLock { $0.ads } }
    func insertAd(broadcastId: String) async throws { try note("ad") }
    func setAdSchedule(broadcastId: String, schedule: AdSchedule) async throws -> AdStatus {
        try note("schedule")
        return AdStatus(on: true, schedule: schedule)
    }
    func moderators(liveChatId: String) async throws -> [Moderator] { state.withLock { $0.moderators } }
    func addModerator(liveChatId: String, channelId: String) async throws -> Moderator {
        try note("moderator")
        let added = Moderator(id: "m-\(channelId)", channelId: channelId, name: channelId)
        state.withLock { $0.moderators.append(added) }
        return added
    }
    func removeModerator(id: String) async throws {
        try note("remove")
        state.withLock { $0.moderators.removeAll { $0.id == id } }
    }
    func statistics(broadcastId: String) async throws -> LiveStatistics { state.withLock { $0.statistics } }
    func pastBroadcasts() async throws -> [Broadcast] { state.withLock { $0.past } }
}

final class FakeParts: LiveParts {
    struct Next {
        var publishFailure: PublishFailure?
        var neverConnect = false
        var publisher: FakePublisher?
    }

    let clock: any LiveClock
    let fakeEngine: FakeEngine
    let fakeProfileStore = FakeProfileStore()
    let fakeLogs = FakeSessionLogs()
    let fakeApi: FakeLiveApi?
    let fakeStudio: FakeStudio?
    let fakeChat: FakeChatHub?
    let personalizer = FakePersonalizer()
    let next = Mutex(Next())

    var engine: any LiveEngine { fakeEngine }
    var profileStore: any ProfileStore { fakeProfileStore }
    var sessionLogs: any SessionLogs { fakeLogs }
    var liveApi: (any LiveApi)? { fakeApi }
    var studio: (any StudioApi)? { fakeStudio }
    var chat: (any ChatHub)? { fakeChat }
    var publisher: FakePublisher? { next.withLock { $0.publisher } }

    init(clock: any LiveClock, signIn: Bool, capabilities: EngineCapabilities) {
        self.clock = clock
        fakeEngine = FakeEngine(clock: clock, capabilities: capabilities)
        fakeApi = signIn ? FakeLiveApi() : nil
        fakeStudio = fakeApi.map(FakeStudio.init)
        fakeChat = signIn ? FakeChatHub() : nil
    }

    let quotaLimit = Mutex(0)
    func limitQuota(_ units: Int) { quotaLimit.withLock { $0 = units } }
    func takeChatLagMs() -> Int64? { nil }
    func personalizer(_ decision: RemoteDecision) -> any Personalizer { personalizer }

    func newPublisher() -> any StreamPublisher & AnyObject {
        next.withLock { next in
            let publisher = FakePublisher(clock: clock, failure: next.publishFailure, neverConnect: next.neverConnect)
            next.publishFailure = nil
            next.publisher = publisher
            return publisher
        }
    }

    func newQualityController(_ config: QualityConfig) -> sending any QualityController { DefaultQualityController(config: config) }
}

struct NoNetwork: Downloader {
    func get(_ url: String, etag: String?, maxBytes: Int) async throws -> Fetched { throw ContractError("圏外") }
}

/// 仮の部品で組んだアプリ1つ。時刻は `time` が決める。
final class TestApp {
    let time: VirtualTime
    let directory: URL
    let parts: FakeParts
    let device = FakeDevice()
    let host = FakeHost()
    let vault = MemoryVault()
    let settings: SettingsStore
    let scenes: SceneRepository
    let keys: StreamKeyStore
    let assets: AssetLibrary
    let history: HistoryStore
    let remote: StateSource<RemoteConfig>
    let controller: LiveController

    var engine: FakeEngine { parts.fakeEngine }
    var api: FakeLiveApi { parts.fakeApi! }
    var chat: FakeChatHub { parts.fakeChat! }
    var status: LiveStatus { controller.status.value }
    var publisher: FakePublisher { parts.publisher! }
    var recordingDirectory: URL { directory.appendingPathComponent("recordings") }

    init(
        signIn: Bool = false, remoteJson: String? = nil, capabilities: EngineCapabilities = FakeEngine.able,
        time: VirtualTime = VirtualTime(), directory: URL? = nil, logs: FakeSessionLogs? = nil
    ) {
        self.time = time
        self.directory = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent("liveapp-\(UUID().uuidString)")
        parts = FakeParts(clock: time, signIn: signIn, capabilities: capabilities)
        if let old = logs?.logs.withLock({ $0 }) {
            let kept = parts.fakeLogs
            kept.logs.withLock { $0 = old }
        }
        let lane = InlineLane()
        settings = SettingsStore(directory: self.directory, lane: lane)
        scenes = SceneRepository(store: FakeSceneStore())
        keys = StreamKeyStore(vault: vault)
        let files = LiveFiles(self.directory)
        let app = AppInfo(version: "1.0.0", build: 1, deviceModel: "iPhone12,3", osVersion: "iOS 18.0")
        let studio = Studio(directory: self.directory, assets: files.assets, vault: vault, nowMs: time.epochMs())
        assets = AssetLibrary(directory: files.assets, studio: studio, clock: time, lane: lane)
        history = HistoryStore(directory: self.directory, recordings: files.recordings, app: app, clock: time, lane: lane)
        let context = RemoteContext(appVersion: "1.0.0", deviceModel: "iPhone12,3", osMajor: 18)
        remote = StateSource(remoteJson.flatMap { RemoteConfig.parse($0, context: context) } ?? RemoteConfig())
        controller = LiveController(
            parts: parts, device: device, settings: settings, scenes: scenes, keys: keys, assets: assets,
            history: history, broadcasts: MadeBroadcasts(directory: self.directory, lane: lane, parts: parts, executor: time),
            remote: remote.state, host: host, app: app, recordingDirectory: files.recordings, executor: time
        )
        tell { await $0.start() }
    }

    deinit {
        let controller = controller
        time.launch { await controller.close() }
        time.runCurrent()
    }

    /// 終える処理を通らずに、アプリが消えた。同じ置き場所で `TestApp` を作れば、次の起動になる。
    func crash() {
        let history = history
        time.launch { await history.close() }
        time.runCurrent()
    }

    /// 進行に頼んで、いま動けるところまで動かす。
    func tell(_ work: @escaping @Sendable (LiveController) async -> Void) {
        let controller = controller
        time.launch { await work(controller) }
        time.runCurrent()
    }

    func ask<Value: Sendable>(_ work: @escaping @Sendable (LiveController) async -> Value) throws -> Value {
        let controller = controller
        return try time.run { await work(controller) }
    }

    func change(_ change: @escaping @Sendable (inout AppSettings) -> Void) {
        let settings = settings
        time.launch { await settings.save(change) }
        time.runCurrent()
    }

    func changeScene(_ change: @escaping @Sendable (Scene) throws -> Scene) {
        let scenes = scenes
        time.launch { await scenes.update { try $0.changingActive(change) } }
        time.runCurrent()
    }

    func liveWithKey() {
        _ = keys.save(Secret("abcd-efgh-1234"))
        tell { await $0.openPreview() }
        tell { await $0.start(.streamKey) }
    }

    func liveWithAccount() {
        tell { await $0.openPreview() }
        tell { await $0.start(.new(title: "朝の散歩", privacy: .unlisted, madeForKids: false)) }
    }
}
