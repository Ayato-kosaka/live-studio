import Foundation
import LiveCore
import LiveMediaCore
import LiveStore
import LiveStream

/// 配信1回ぶんの、変わらない持ち物。変わる方は `LiveController.Notes`。
struct LiveSession: Sendable {
    let target: PublishTarget
    /// 配信キーだけの配信では nil。
    let api: (any LiveApi)?
    let publisher: any StreamPublisher & AnyObject
    let log: any SessionLog
    let startedAtMs: Int64
    let title: String

    /// 送信の始め直しを1つずつ行う（送信の失敗と、映像の作り直しが重なることがある）。
    let sending = AsyncLock()

    var id: String { log.header.sessionId }
}

/// 配信の組み立てと進行。部品（映像・送信・コメント・自動制御・記録）をつなぎ、画面に `status` を見せる。
///
/// アプリに1つ。画面が消えても・裏に回っても続く。`status` のほか、操作の関数はどれもすぐ戻る（長い仕事は中で続ける）。
public actor LiveController {
    /// 配信1回のあいだに変わるもの。
    struct Notes {
        var quality: any QualityController
        var outcome: OutcomeRecorder
        var recordings: [URL] = []
        var recordingInterrupted = false
        /// 利用者は録画し続けたい。映像を作り直したあと、続きを録るために覚える。
        var wantsRecording = false
        /// YouTube の側で配信が始まったのを見た。
        var reachedLive = false
        var load: ProcessLoad?
        /// 一度でもつながった。遅らせて送るとき（F-30）は、溜まるまでつながらない。
        var connected = false
        var insights: InsightsRecorder
        /// データベースに、まだ書いていない記録。
        var book: SessionBook
        /// `book` に投げ銭を付けている、コメントの読み先。
        var bookChatId: String?
        /// いちばん長く使ったものが、次の初期値の材料になる（仕様5章）。
        var sceneSeconds: [String: Int] = [:]
        var effectSeconds: [EffectSettings: Int] = [:]
        /// 記録に書いた、動いている機能と不調。
        var features: Set<Feature> = []
        var problems: Set<EngineFailure> = []
    }

    enum Timing {
        static let restartDelayMs: Int64 = 3_000
        static let maxRestartDelayMs: Int64 = 30_000
        /// 送り直しは、前の接続が相手に残っているだけのことが多いので、長くは待たない。
        static let maxResendDelayMs: Int64 = 10_000
        /// 作り直しが効いたと見てよい長さ。
        static let steadyMs: Int64 = 10_000
        static let heatEverySec = 10
        /// 測るのが重いので、毎秒は測らない。
        static let loadEverySec = 10
        static let goLivePollMs: Int64 = 5_000
        static let broadcastCheckMs: Int64 = 5 * 60_000
        /// 投げ銭と出来事を、まとめて書く間。
        static let recordEveryMs: Int64 = 1_000
        static let completeAttempts = 3
        static let apiTimeoutMs: Int64 = 15_000
        /// 溜めた分を送り終えるのを、溜めた長さのあと、どれだけ待つか。
        static let drainSlackMs: Int64 = 60_000
        /// 端末の時計と YouTube の時計のずれとして見込む分。
        static let clockSlackMs: Int64 = 10_000
        /// コメントのやり直しがこれだけ続いたら、画面に知らせる。
        static let chatStalledMs: Int64 = 30_000
    }

    private static let minKbps = 1_000
    let pacer = QuotaPacer()

    let parts: any LiveParts
    let device: any DeviceMonitor
    let settings: SettingsStore
    let scenes: SceneRepository
    let keys: StreamKeyStore
    let assets: any AssetResolver
    let history: HistoryStore
    let host: any LiveHost
    let app: AppInfo
    let recordingDirectory: URL
    let spawn: Spawner

    private let fetchedRemote: StateValue<RemoteConfig>
    private let fixedRemote: StateSource<RemoteConfig>
    private let current = StateSource(LiveStatus())
    private let suggested = StateSource<StartSuggestion?>(nil)
    private let picture = StateSource(PictureInput())
    let spam = SpamWatch()
    let alerts: AlertQueue

    public nonisolated var status: StateValue<LiveStatus> { current.state }

    /// 遠隔設定。配信の途中で画質や機能が勝手に変わらないように、配信中は始めたときのまま変えない。
    public nonisolated var remote: StateValue<RemoteConfig> { fixedRemote.state }

    /// 次の配信の初期値。画面は、利用者の設定から変えた理由だけを短く知らせる。
    public nonisolated var suggestion: StateValue<StartSuggestion?> { suggested.state }

    /// 画面の側が描いて映像に渡すもの（QR・重ねるコメント・お絵描き・ウィジェット）の元。
    public nonisolated var pictured: StateValue<PictureInput> { picture.state }

    /// 迷惑かもしれないコメント（F-10）。選ぶだけで、消すのは配信者。
    public nonisolated var suspects: StateValue<[SpamSuspect]> { spam.suspects }

    /// 記録に足したことの知らせ。
    let recorded = StateSource(0)
    /// 記録を書く・消すを1つずつ行う。
    let recordLock = AsyncLock()

    /// 準備・開始・終了を1つずつ行う。
    private let transition = AsyncLock()
    private var startJob: Task<Void, Never>?
    var session: LiveSession?
    var notes: Notes?
    /// この配信のあいだだけ動く仕事。
    var jobs: [Task<Void, Never>] = []
    private(set) var preparedFor: EngineConfig?
    private var ignoreSuggestion = false
    private var previewWanted = false
    /// 準備の画面を開いているあいだに、選んだ画質が使えないと分かった。
    private var lowered = false
    private var shownEffects = EffectSettings()
    private var trialEffects: EffectSettings?
    /// 指で動かしている途中の小窓。離したら場面に書く。
    private var trialPip: Frame?
    private var commentOverlay = CommentOverlay()
    private var overlayWake: Task<Void, Never>?
    private var reaction: Reaction?
    private var openingJob: Task<Void, Never>?
    let broadcasts: MadeBroadcasts
    /// この開始で作った枠。始まるまでにやめたら消す。
    private var madeBroadcastId: String?
    private var followers: [Task<Void, Never>] = []

    /// `executor` は、試験で時刻と実行の順を決めるため。アプリでは nil。
    public init(
        parts: any LiveParts, device: any DeviceMonitor, settings: SettingsStore, scenes: SceneRepository,
        keys: StreamKeyStore, assets: any AssetResolver, history: HistoryStore, broadcasts: MadeBroadcasts,
        remote: StateValue<RemoteConfig>, host: any LiveHost, app: AppInfo, recordingDirectory: URL,
        executor: (any TaskExecutor)? = nil
    ) {
        self.parts = parts
        self.device = device
        self.settings = settings
        self.scenes = scenes
        self.keys = keys
        self.assets = assets
        self.history = history
        self.broadcasts = broadcasts
        self.host = host
        self.app = app
        self.recordingDirectory = recordingDirectory
        spawn = Spawner(executor: executor)
        fetchedRemote = remote
        fixedRemote = StateSource(remote.value)
        alerts = AlertQueue(clock: parts.clock) { [picture] in picture.value.scene?.alert }
    }

    /// 設定・場面・端末の変化を、映像と音につなぐ。作った後に1回だけ呼ぶ。
    public func start() {
        guard followers.isEmpty else { return }
        let engine = parts.engine
        followers = [
            follow([fetchedRemote.changes, status.changes], { $0.status.value.isOnAir ? nil : $0.fetchedRemote.value }) {
                if let config = $1 { $0.fixedRemote.send(config) }
            },
            follow([remote.changes], { $0.remote.value.decision.quotaPerDevice }) { me, units in me.parts.limitQuota(units) },
            follow([engine.state.changes], { _ in engine.state.value }) { me, state in me.update { $0.engine = state } },
            follow([engine.problems.changes], { _ in engine.problems.value.active }) { me, active in me.update { $0.problems = active } },
            follow([engine.stats.changes], { _ in engine.stats.value }) { me, stats in
                me.update {
                    $0.micPeak = stats.micPeak
                    $0.bgmFailed = stats.bgmFailed
                }
            },
            follow([engine.captionState.changes], { _ in engine.captionState.value }) { me, state in me.update { $0.captions = state } },
            follow([engine.recording.changes], { _ in engine.recording.value }) { $0.onRecording($1) },
            follow([scenes.collection.changes, remote.changes, status.changes], { $0.shownScene() }) { me, scene in
                guard let scene else { return }
                engine.setScene(scene)
                me.picture.send(PictureInput(scene: scene, comments: me.picture.value.comments))
                me.pushOverlay()
                engine.setCaptions(engine.capabilities.captions && scene.layers.contains {
                    if case .captions(let layer) = $0 { layer.visible } else { false }
                })
            },
            follow([settings.state.changes], { PreviewSetting($0.settings.value) }) { me, _ in
                if me.previewWanted, !me.status.value.isOnAir { me.openPreview() }
            },
            follow([settings.state.changes, remote.changes], {
                $0.remote.value.isOn(.beauty) ? $0.settings.value.effects : EffectSettings()
            }) { me, effects in
                me.shownEffects = effects
                me.trialEffects = nil
                engine.setEffects(effects)
            },
            follow([status.changes, suggestion.changes, settings.state.changes, scenes.collection.changes, engine.stats.changes], { $0.heatNow() }) { me, cuts in
                me.update { $0.heat = cuts }
            },
            follow([device.state.changes, engine.stats.changes], {
                [$0.device.state.value.thermal, engine.stats.value.cameraStatus]
            }, skipsFirst: true) { me, _ in me.followHeatWhilePreparing() },
            // 手で決めるのを止められたら、いまの分も自動に戻す。
            follow([remote.changes], { $0.remote.value.isOn(.manualCamera) }) { me, _ in me.changeCamera { _ in } },
            follow([settings.state.changes], { $0.settings.value.stabilization }) { me, on in me.changeCamera { $0.stabilization = on } },
            follow([settings.state.changes], { $0.settings.value.standbyImageId }) { _, id in engine.setStandby(id.map { .asset($0) } ?? .standard) },
            follow([settings.state.changes, remote.changes], { me in
                me.settings.value.externalCamera && me.remote.value.isOn(.externalCamera) ? me.keys.externalCameraKey() : nil
            }) { engine.setExternalCamera($1) },
            follow([settings.state.changes, device.state.changes], {
                $0.settings.value.muteDuringCalls && $0.device.state.value.inCall
            }) { me, muted in me.update { $0.mutedByCall = muted } },
            follow([settings.state.changes, remote.changes, status.changes], { $0.wantedAudio() }) { engine.setAudioControls($1) },
        ]
        followers.append(follow([status.changes], { $0.status.value.broadcast }) { me, broadcast in
            guard let broadcast else { return }
            me.notes?.book.update(BroadcastRecord(broadcast))
            me.touchRecords()
        })
        guard let chat = parts.chat else { return }
        followers += [
            follow([status.changes, remote.changes], { $0.wantedChat() }) { me, id in
                if let id { chat.start(liveChatId: id, earlier: me.earlierSupport(id)) } else { chat.stop() }
            },
            follow([chat.pinned.changes, chat.display.changes, alerts.current.changes], {
                _ in chat.display.value.events.map(\.dedupeKey) + [chat.pinned.value?.dedupeKey ?? ""]
            }, always: true) { me, _ in me.pushOverlay() },
            follow([chat.pinned.changes, picture.state.changes], {
                [chat.pinned.value?.id, $0.picture.value.scene?.pinnedComment?.hideAfterMs.map(String.init)]
            }) { me, _ in me.schedulePinnedExpiry() },
        ]
    }

    /// 全部の見張りをやめる（試験とプレビューのあとの片づけ）。
    public func close() {
        followers.forEach { $0.cancel() }
        followers = []
        jobs.forEach { $0.cancel() }
        startJob?.cancel()
        overlayWake?.cancel()
        openingJob?.cancel()
    }

    /// 見張りをやめ、カメラとマイクを放す。このあとは使えない。
    public func shutDown() async {
        close()
        await transition.withLock { if !status.value.isOnAir { await releaseEngine() } }
    }

    func update(_ change: (inout LiveStatus) -> Void) {
        var next = current.value
        change(&next)
        current.send(next)
    }

    /// `sources` のどれかが変わるたびに `value` を読み直し、前と違えば `apply` を呼ぶ。最初の値でも1回呼ぶ（`skipsFirst` なら呼ばない）。
    func follow<Value: Equatable & Sendable>(
        _ sources: [Changes],
        _ value: @escaping @Sendable (isolated LiveController) -> Value,
        skipsFirst: Bool = false,
        always: Bool = false,
        _ apply: @escaping @Sendable (isolated LiveController, Value) -> Void
    ) -> Task<Void, Never> {
        let ticks = Changes.any(of: sources, spawn: spawn)
        return spawn { [self] in
            var last: Value?
            for await _ in ticks {
                last = await step(value, after: last, skipsFirst: skipsFirst, always: always, apply)
            }
        }
    }

    private func step<Value: Equatable & Sendable>(
        _ value: @Sendable (isolated LiveController) -> Value, after last: Value?, skipsFirst: Bool, always: Bool,
        _ apply: @Sendable (isolated LiveController, Value) -> Void
    ) -> Value {
        let next = value(self)
        if let last { if always || last != next { apply(self, next) } } else if !skipsFirst { apply(self, next) }
        return next
    }

    // MARK: 準備

    /// 画面が前に出た・許可が下りた・向きや画質を変えたときに呼ぶ。配信中は何もしない。
    public func openPreview() {
        previewWanted = true
        spawn { [self] in
            await transition.withLock { if !status.value.isOnAir { _ = await prepareEngine() } }
        }
    }

    /// 画面が後ろに回ったときに呼ぶ。配信中でなければ、カメラとマイクを放す。
    public func closePreview() {
        previewWanted = false
        spawn { [self] in
            await transition.withLock { if !status.value.isOnAir { await releaseEngine() } }
        }
    }

    /// 自動の提案を使わず、設定した画質で始める。次の配信からはまた提案する。
    public func useOwnSettings() {
        ignoreSuggestion = true
        openPreview()
    }

    private func prepareEngine() async -> Bool {
        guard device.hasCameraAndMicrophone() else { return false }
        let setting = settings.value
        await scenes.update { $0.active(for: setting.orientation) }
        let suggestion = await suggest(setting)
        guard let config = engineConfig(setting, suggestion.config, preview: .full) else { return false }
        if config == preparedFor, parts.engine.state.value == .ready { return true }
        await releaseEngine()
        await parts.engine.prepare(config)
        preparedFor = config
        update { $0.quality = config.quality }
        return parts.engine.state.value == .ready
    }

    private func engineConfig(_ setting: AppSettings, _ config: QualityConfig, preview: PreviewMode? = nil) -> EngineConfig? {
        var quality = startController(config).state
        // 準備の画面では、熱くても映りを見せる。
        if let preview { quality.preview = preview }
        return try? EngineConfig(
            orientation: setting.orientation, quality: quality, keyFrameIntervalSec: setting.keyFrameSec,
            codec: setting.hevc && !lowered && remote.value.isOn(.hevc) && parts.engine.capabilities.hevc ? .hevc : .h264,
            animatedImages: remote.value.isOn(.motion)
        )
    }

    /// いまの熱を先に渡しておく。熱い端末で始めた直後に、解像度を変えて画が乱れるのを避ける。
    private func startController(_ config: QualityConfig) -> sending any QualityController {
        var controller = parts.newQualityController(config)
        _ = controller.accept(.thermal(ThermalInput(
            atMs: parts.clock.monotonicMs(), status: device.state.value.thermal, cameraStatus: parts.engine.stats.value.cameraStatus
        )))
        return controller
    }

    /// 準備の画面を開いているあいだに、熱くなった・冷めた。開き直さずに合わせるので、冷めれば小窓も動く映像に戻る。
    private func followHeatWhilePreparing() {
        guard previewWanted, !status.value.isOnAir else { return }
        spawn { [self] in
            await transition.withLock { await adjustPrepared() }
        }
    }

    private func adjustPrepared() {
        guard !status.value.isOnAir, parts.engine.state.value == .ready, let before = preparedFor, let config = suggested.value?.config,
              let next = engineConfig(settings.value, config, preview: .full), next != before,
              // 画質のほかも変わっていたら、開き直す側に任せる。
              let same = try? EngineConfig(
                  orientation: before.orientation, quality: next.quality, keyFrameIntervalSec: before.keyFrameIntervalSec,
                  audioBitrateKbps: before.audioBitrateKbps, codec: before.codec, animatedImages: before.animatedImages
              ), same == next
        else { return }
        parts.engine.applyQuality(next.quality)
        preparedFor = next
        update { $0.quality = next.quality }
    }

    private func heatNow() -> Set<HeatCut> {
        guard let quality = status.value.quality, let target = suggested.value?.config.target else { return [] }
        return heatCuts(
            quality, target: target, effects: remote.value.isOn(.beauty) ? settings.value.effects : EffectSettings(), scene: shownScene(),
            inset: parts.engine.stats.value.heldInset
        )
    }

    private func releaseEngine() async {
        if parts.engine.state.value != .idle { await parts.engine.release() }
        preparedFor = nil
        // ライトは、次に開いたときに点いたままにしない。
        if status.value.camera.torch { changeCamera { $0.torch = false } }
    }

    /// 提案のうち使うのは画質だけ。よく使う場面と補正（仕様5章）は、最後に使った設定を黙って上書きしてしまうので当てない。
    private func suggest(_ setting: AppSettings) async -> StartSuggestion {
        let decision = remote.value.decision
        let target = possible(setting.quality)
        let own = (try? QualityConfig(
            target: target, minBitrateKbps: min(Self.minKbps, target.videoBitrateKbps), widgetFps: decision.widgetFps, thermal: decision.thermal
        )) ?? QualityConfig()
        var result = StartSuggestion(config: own)
        if !ignoreSuggestion, remote.value.isOn(.personalization) {
            let now = device.state.value
            result = parts.personalizer(decision).suggest(profile: await parts.profileStore.load(), context: StartContext(
                network: now.network ?? .other, charging: now.charging == true, userTarget: target
            ))
        }
        suggested.send(result)
        return result
    }

    /// この端末でできるところまでに収める（別の端末から移した設定・前に始められなかった画質・遠隔設定で止めた高い画質）。
    private func possible(_ target: QualityTarget) -> QualityTarget {
        let able = parts.engine.capabilities
        let capped = lowered || !remote.value.isOn(.highQuality)
        let resolution = min(target.resolution, able.maxResolution, capped ? .p1080 : .p1440)
        let fps = min(target.fps, capped ? 30 : max(able.maxFps, 30))
        if resolution == target.resolution, fps == target.fps { return target }
        let kbps = min(target.videoBitrateKbps, AppSettings.defaultBitrateKbps(resolution, fps: fps))
        return (try? QualityTarget(resolution: resolution, fps: fps, videoBitrateKbps: kbps)) ?? QualityTarget()
    }

    // MARK: 開始と終了

    /// 配信を始める。アプリが前にあるときだけ呼ぶ（OS が、裏からのカメラの開始を断るため）。
    public func start(_ request: StartRequest) {
        guard !status.value.isOnAir, startJob == nil else { return }
        update {
            $0.stage = .starting
            $0.startFailure = nil
            $0.startedLowered = false
            $0.setupProblems = []
            $0.ads = nil
            $0.apiProblem = false
        }
        startJob = spawn { [self] in
            await transition.withLock { await self.startLocked(request) }
        }
    }

    /// 始まる前にやめる。
    public func cancelStart() {
        if status.value.stage == .starting { startJob?.cancel() }
    }

    public func dismissStartFailure() { update { $0.startFailure = nil } }

    public func dismissStartedLowered() { update { $0.startedLowered = false } }

    public func dismissSetupProblems() { update { $0.setupProblems = [] } }

    public func dismissApiProblem() { update { $0.apiProblem = false } }

    public func recapShown() { update { $0.finishedRecapId = nil } }

    /// 配信を終える。`completeBroadcast` が false なら、この端末だけ止めて配信枠を残す（別の端末で続けるため）。
    /// `sendingRest` なら、遅らせて溜めた分（F-30）を送り切ってから終える。
    public func end(completeBroadcast: Bool, sendingRest: Bool = false) {
        spawn { [self] in
            await transition.withLock {
                if let live = await self.session, self.status.value.stage == .live {
                    await self.endLocked(live, completeBroadcast, sendingRest)
                }
            }
        }
    }

    private func startLocked(_ request: StartRequest) async {
        defer { startJob = nil }
        var failure: StartFailure?
        do {
            try Task.checkCancellation()
            failure = try await begin(request)
            if failure == nil { return }
        } catch let error as LiveApiError {
            failure = error.asStartFailure
        } catch is CancellationError {
            failure = nil
        } catch {
            // 部品の思わぬ失敗で、始める画面に戻れなくしない。
            failure = Task.isCancelled ? nil : .other
        }
        if Task.isCancelled { failure = nil }
        await spawn.toTheEnd { [self, failure] in
            await abandonStart()
            await update {
                $0.stage = .preparing
                $0.startFailure = failure
            }
            if await previewWanted { _ = await prepareEngine() } else { await releaseEngine() }
        }
    }

    /// 始められたら nil。
    private func begin(_ request: StartRequest) async throws -> StartFailure? {
        guard device.hasCameraAndMicrophone() else { return .permission }
        guard await host.enter() else { return .background }
        guard try await prepareToStart() else { return parts.engine.state.value.asStartFailure }
        try Task.checkCancellation()

        guard let (target, broadcast) = try await resolve(request) else { return .noStreamKey }
        try Task.checkCancellation()
        guard let config = suggested.value?.config else { return .other }
        let clock = parts.clock
        let header = SessionHeader(
            sessionId: UUID().uuidString.lowercased(), startedAtEpochMs: clock.epochMs(),
            deviceModel: app.deviceModel, osVersion: app.osVersion, appVersion: app.version,
            remoteRevision: remote.value.decision.revision
        )
        let live = LiveSession(
            target: target, api: broadcast == nil ? nil : parts.liveApi, publisher: parts.newPublisher(),
            log: try await parts.sessionLogs.create(header), startedAtMs: clock.monotonicMs(), title: broadcast?.title ?? ""
        )
        let controller = startController(config)
        let quality = controller.state
        session = live
        notes = Notes(quality: controller, outcome: OutcomeRecorder(
            startedAtMs: clock.monotonicMs(), startedAtEpochMs: clock.epochMs(), target: config.target,
            charging: device.state.value.charging == true
        ), insights: InsightsRecorder(startedAtEpochMs: header.startedAtEpochMs), book: SessionBook(SessionStart(
            header: header, destination: broadcast == nil ? .streamKey : .account, titleInput: request.titleInput,
            orientation: settings.value.orientation, target: config.target
        )))
        update {
            $0.broadcast = broadcast
            $0.viewers = nil
            $0.publish = .connecting
            $0.quality = quality
        }
        let delayMs = remote.value.isOn(.streamDelay) ? Int64(settings.value.delaySec) * 1_000 : 0
        live.publisher.setDelay(ms: delayMs)
        update { $0.delayMs = delayMs }
        let engine = parts.engine
        job { [requests = live.publisher.keyFrameRequests] _ in for await _ in requests { engine.requestKeyFrame() } }
        engine.applyQuality(quality)
        engine.addSink(live.publisher)
        // 送り先を決めているあいだ（通信で数秒）にも、カメラや GPU は失われる。
        try await engine.start()
        try Task.checkCancellation()
        if !engine.state.value.isRunning, try await !retryLowered() { return engine.state.value.asStartFailure }
        try live.publisher.start(target)
        jobs.append(follow([live.publisher.state.changes], { _ in live.publisher.state.value }) { me, state in me.update { $0.publish = state } })

        wait: for await _ in Changes.any(of: [engine.state.changes, live.publisher.state.changes], spawn: spawn) {
            if engine.state.value.isFailed { return engine.state.value.asStartFailure }
            switch live.publisher.state.value {
            // 遅らせるときは、鍵と回線を確かめ終えたら配信中の画面へ進む。見ている人には、いまからの分が届く。
            case .live, .delayed: break wait
            case .failed(let cause): return cause.asStartFailure
            case .idle, .connecting, .reconnecting: continue
            }
        }
        try Task.checkCancellation()

        await openBook()
        await saveRecords()
        if let id = madeBroadcastId { await broadcasts.used(id) }
        madeBroadcastId = nil
        update {
            $0.stage = .live
            $0.startedAtMs = clock.monotonicMs()
        }
        mark(.streamStarted)
        let ignored = remote.value.decision.ignored
        if !ignored.isEmpty { mark(.error, "remote: \(ignored.joined(separator: ", "))") }
        if case .resume = request {} else { startOpening() }
        run(live, broadcast)
        if settings.value.autoRecord { startRecording() }
        return nil
    }

    /// 選んだ画質で準備できなければ、どの端末でも使える形（H.264・30コマ・1080p）に下げて1回だけやり直す（F-27）。
    private func prepareToStart() async throws -> Bool {
        if await prepareEngine() { return true }
        try Task.checkCancellation()
        return try await lower()
    }

    /// 始めた瞬間に符号化器が断ったとき。受け手は付いたままなので、そのまま続けられる。
    private func retryLowered() async throws -> Bool {
        guard try await lower() else { return false }
        if let quality = preparedFor?.quality, let config = suggested.value?.config {
            notes?.quality = startController(config)
            update { $0.quality = quality }
            parts.engine.applyQuality(notes?.quality.state ?? quality)
        }
        try await parts.engine.start()
        return parts.engine.state.value.isRunning
    }

    private func lower() async throws -> Bool {
        let quality = settings.value.quality
        guard !lowered, parts.engine.state.value == .failed(.encoder) || parts.engine.state.value == .failed(.gpu),
              settings.value.hevc || quality.fps > 30 || quality.resolution > .p1080
        else { return false }
        lowered = true
        guard await prepareEngine() else { return false }
        update { $0.startedLowered = true }
        return true
    }

    /// 送り先を決める。配信キーが無ければ nil。
    private func resolve(_ request: StartRequest) async throws -> (PublishTarget, Broadcast?)? {
        if request == .streamKey {
            guard let key = keys.load() else { return nil }
            return (try PublishTarget(streamKey: key), nil)
        }
        guard let api = parts.liveApi else { throw LiveApiError(.unauthorized) }
        let broadcast: Broadcast
        switch request {
        case .streamKey: return nil
        case .new(let title, let privacy, let madeForKids):
            let setup = settings.value.setup
            broadcast = try await broadcasts.create(NewBroadcast(
                title: title, privacy: privacy, madeForKids: madeForKids, description: setup.description
            ))
            madeBroadcastId = broadcast.id
            try await applyPlayback(setup, to: broadcast.id)
            job { await $0.applyRest(of: setup, to: broadcast.id) }
        case .resume(let id):
            // 前に消せなかった空の枠を、一覧から選んで始めることもある。
            await broadcasts.used(id)
            let found = try await api.broadcast(id: id)
            broadcast = found.autoStop ? try await keepOpen(api, found) : found
        }
        if broadcast.status == .complete || broadcast.status == .revoked { throw LiveApiError(.invalidTransition, reason: "complete") }
        if let bound = broadcast.boundStreamId {
            // 続きからのときは、枠に結ばれている入口をそのまま使う。結び替えると、見ている人の再生が切れる。
            let stream = try await api.stream(id: bound)
            return (try PublishTarget(url: stream.rtmpsUrl, streamKey: stream.streamKey), broadcast)
        }
        let stream = try await api.reusableStream()
        let ready = try await api.bind(broadcastId: broadcast.id, streamId: stream.id)
        return (try PublishTarget(url: stream.rtmpsUrl, streamKey: stream.streamKey), ready)
    }

    /// ほかで作った枠の自動終了を切る。切れなくても配信はできるので、始めるのは止めない。
    private func keepOpen(_ api: any LiveApi, _ broadcast: Broadcast) async throws -> Broadcast {
        do {
            return try await api.disableAutoStop(id: broadcast.id)
        } catch let error as LiveApiError where error.kind != .unauthorized {
            return broadcast
        }
    }

    private func abandonStart() async {
        let live = session
        session = nil
        notes = nil
        await stopJobs()
        if let live {
            parts.engine.removeSink(live.publisher)
            await live.publisher.stop()
            live.publisher.close()
            await parts.engine.stop()
            await live.log.finish()
            await parts.sessionLogs.delete(live.id)
        }
        // 映像を止めてから消す。届いていると、消しているあいだに始まる。
        if let id = madeBroadcastId { broadcasts.discard(id) }
        madeBroadcastId = nil
        await host.leave()
        update {
            $0.publish = .idle
            $0.delayMs = 0
            $0.setupProblems = []
            $0.broadcast = nil
            $0.startedAtMs = nil
        }
    }

    private func endLocked(_ live: LiveSession, _ completeBroadcast: Bool, _ sendingRest: Bool) async {
        update { $0.stage = .ending }
        await stopJobs()
        parts.chat?.stop()
        await finishRecording()
        // 録画の終わりの知らせは後から届くことがあるので、いまの値を直接読んでおく。
        noteRecording(parts.engine.recording.value)
        mark(.streamStopped)
        parts.engine.removeSink(live.publisher)
        if sendingRest, status.value.delayMs > 0 {
            await parts.engine.stop()
            // 回線が戻らないときに、終われなくならないように切る。
            _ = try? await withTimeout(ms: status.value.delayMs + Timing.drainSlackMs, clock: parts.clock) { await live.publisher.drainDelay() }
        }
        await live.publisher.stop()
        live.publisher.close()
        await parts.engine.stop()
        // 映像を止めてから枠を閉じる。先に閉じると、切られたと見てつなぎ直しに行く。
        let broadcast = status.value.broadcast
        var leftOpen: String?
        if completeBroadcast, let api = live.api, let id = broadcast?.id, await !complete(api, id) { leftOpen = id }
        let summary = await live.log.finish()
        let files = notes?.recordings ?? []
        // ログアウトの消去と順に行う。重なると、消したあとに書き戻す。
        let signedOut = await recordLock.withLock {
            let signedOut = live.api != nil && notes?.book.isSignedOut == true
            notes?.book.minutes.finish()
            let recap = Recap(
                summary: summary, title: broadcast?.title ?? live.title, watchUrl: broadcast?.watchUrl, recordings: files.map(\.lastPathComponent),
                recordingInterrupted: notes?.recordingInterrupted ?? false, leftOpenBroadcastId: leftOpen,
                insights: notes?.insights.snapshot().nonEmpty
            )
            var ended = UnsavedSession(recap: recap, page: notes?.book.take(nowEpochMs: parts.clock.epochMs()), end: SessionEnd(
                endedAtMs: parts.clock.epochMs(), summary: summary, recordings: files.map(RecordingRecord.init),
                recordingInterrupted: recap.recordingInterrupted, leftOpen: leftOpen != nil
            ))
            if signedOut { ended.forgetYouTube() }
            await history.finish(ended)
            return signedOut
        }
        // 書いている途中には消せなかった、この回の計測の中の数。
        if signedOut { await parts.sessionLogs.forgetYouTube(live.id) }
        if remote.value.isOn(.personalization) { await learn() }
        spam.clear()
        openingJob?.cancel()
        session = nil
        notes = nil
        ignoreSuggestion = false
        lowered = false
        reaction = nil
        await host.leave()
        update {
            $0.stage = .preparing
            $0.publish = .idle
            $0.startedAtMs = nil
            $0.broadcast = nil
            $0.publicLive = nil
            $0.support = SupportTotals()
            $0.notRecorded = false
            $0.viewers = nil
            $0.sentKbps = 0
            $0.micMuted = false
            $0.camera.off = false
            // 広い絵のまま次の準備に戻らない。
            $0.camera.zoom = 1
            $0.openingEndsAtMs = nil
            $0.startedLowered = false
            $0.setupProblems = []
            $0.ads = nil
            $0.delayMs = 0
            $0.finishedRecapId = live.id
            $0.apiProblem = false
            $0.chatStalled = false
        }
        parts.engine.setCameraControls(status.value.camera)
        await releaseEngine()
    }

    private func stopJobs() async {
        let running = jobs
        jobs = []
        running.forEach { $0.cancel() }
        for job in running { await job.value }
    }

    func job(_ work: @escaping @Sendable (LiveController) async -> Void) {
        jobs.append(spawn { [self] in await work(self) })
    }

    /// 終えるときに閉じられなかった配信枠を、もう一度閉じに行く。閉じられたら true。
    public func completeLeftOpen(_ recap: Recap) async -> Bool {
        guard let api = parts.liveApi else { return false }
        guard let id = recap.leftOpenBroadcastId else { return true }
        guard await complete(api, id) else { return false }
        await history.completed(id)
        return true
    }

    private func complete(_ api: any LiveApi, _ id: String) async -> Bool {
        for attempt in 1...Timing.completeAttempts {
            do {
                let done = try await withTimeout(ms: Timing.apiTimeoutMs, clock: parts.clock) { try await api.complete(broadcastId: id) }
                if done != nil { return true }
            } catch let error as LiveApiError where error.kind != .transient && error.kind != .rateLimited {
                return false
            } catch {}
            if attempt < Timing.completeAttempts { try? await parts.clock.sleep(ms: 2_000) }
        }
        return false
    }

    private func learn() async {
        guard let notes else { return }
        let profile = await parts.profileStore.load()
        let outcome = notes.outcome.finish(
            atMs: parts.clock.monotonicMs(), sceneId: notes.sceneSeconds.max { $0.value < $1.value }?.key,
            effects: notes.effectSeconds.max { $0.value < $1.value }?.key ?? EffectSettings()
        )
        let next = parts.personalizer(remote.value.decision).learn(profile: profile, outcome: outcome)
        // 録画で空きが無くなったときなど、残せなくても、終える手順は続ける。
        if next != profile { try? await parts.profileStore.save(next) }
    }

    // MARK: 配信中の操作

    /// 保存せずに見せるだけ。つまみを動かしている途中に使う。
    public func showEffects(_ effects: EffectSettings) {
        guard remote.value.isOn(.beauty) else { return }
        trialEffects = effects
        parts.engine.setEffects(effects)
    }

    /// 手元の映りだけ、左から `share` の幅を、直す前の絵にする。視聴者に届く絵は変わらない。
    public func showOriginal(_ share: Float) { parts.engine.showOriginal(share) }

    /// 小窓を指で動かしている途中。保存しない。nil なら、場面のとおりに戻す。
    public func showPip(_ frame: Frame?) {
        trialPip = frame
        if let scene = shownScene() { parts.engine.setScene(scene) }
    }

    /// 小窓の位置・大きさ・形を決めて、使っている場面に残す（F-04）。
    public func changePip(_ change: @escaping @Sendable (Layer.CameraPip) -> Layer.CameraPip) async {
        await scenes.update { $0.changingActive { $0.changingPip(change) } }
        // 残してから外す。先に外すと、一瞬だけ元の場所に戻る。
        showPip(nil)
    }

    public func setMuted(_ on: Bool) { update { $0.micMuted = on } }

    public func toggleMute() { setMuted(!status.value.micMuted) }

    public func setCameraOff(_ on: Bool) { changeCamera { $0.off = on } }

    public func flipCamera() async { await setFacing(scenes.value.active?.camera?.facing == .front ? .back : .front) }

    public func setFacing(_ facing: CameraFacing) async {
        guard let now = scenes.value.active?.camera?.facing, now != facing else { return }
        // ライトは背面だけなので、切り替えるときに消す。倍率と手で決めた値は、カメラごとに範囲が違う。
        changeCamera {
            $0 = $0.resettingManual()
            $0.zoom = 1
            $0.torch = false
        }
        await scenes.update { $0.changingActive { $0.facing(facing) } }
        mark(.cameraSwitched)
    }

    /// いま映しているカメラでできること。
    public nonisolated func activeCamera() -> CameraCapabilities? {
        guard let facing = scenes.value.active?.camera?.facing else { return nil }
        return parts.engine.capabilities.cameras.first { $0.facing == facing }
    }

    public func setZoom(_ zoom: Float) {
        guard let camera = activeCamera(), zoom.isFinite else { return }
        changeCamera { $0.zoom = min(max(zoom, camera.minZoom), camera.maxZoom) }
    }

    public func setTorch(_ on: Bool) {
        if on, activeCamera()?.hasTorch != true { return }
        changeCamera { $0.torch = on }
    }

    /// 明るさ・ピント・ISO・シャッター速度・色温度（F-28）。範囲の外は映像の側が収める。
    public func adjustCamera(_ change: @Sendable (inout CameraControls) -> Void) { changeCamera(change) }

    func changeCamera(_ change: (inout CameraControls) -> Void) {
        let manual = remote.value.isOn(.manualCamera)
        update {
            change(&$0.camera)
            if !manual { $0.camera = $0.camera.resettingManual() }
        }
        parts.engine.setCameraControls(status.value.camera)
    }

    /// 題・公開範囲を変える（F-02）。
    public func updateBroadcast(title: String, privacy: Privacy) async {
        guard let api = session?.api, let id = status.value.broadcast?.id else { return }
        do {
            let updated = try await api.updateBroadcast(id: id, title: title, privacy: privacy)
            guard status.value.broadcast?.id == id else { return }
            notes?.book.retitle(title)
            update {
                $0.broadcast = updated
                $0.apiProblem = false
            }
        } catch {
            update { $0.apiProblem = true }
        }
    }

    /// ログインなしで、公開の配信のコメントを読む（F-35）。nil でやめる。
    public func readPublicChat(_ live: PublicLive?) async {
        await openBook(reading: live)
        update { $0.publicLive = live }
    }

    /// 演出を1回出す（F-25）。
    public func react(_ kind: ReactionKind) {
        guard remote.value.isOn(.motion) else { return }
        reaction = Reaction(id: (reaction?.id ?? 0) + 1, kind: kind)
        pushOverlay()
    }

    /// 迷惑ではないと分かった。もう挙げない。
    public func notSpam(_ eventId: String) { spam.dismiss(eventId) }

    public func toggleRecording() { setRecording(!status.value.isRecording) }

    public func setRecording(_ on: Bool) {
        if on { return startRecording() }
        notes?.wantsRecording = false
        spawn { [self] in await finishRecording() }
    }

    func startRecording() {
        guard status.value.stage == .live, remote.value.isOn(.recording) else { return }
        notes?.wantsRecording = true
        parts.engine.startRecording(RecordingConfig(
            directory: recordingDirectory, splitEveryMs: Int64(settings.value.recordSplitMinutes) * 60_000
        ))
    }

    private func finishRecording() async {
        if case .on = parts.engine.recording.value { await parts.engine.stopRecording() }
    }

    private func onRecording(_ state: RecordingState) {
        let wasOn = status.value.isRecording
        update { $0.recording = state }
        if case .on = state, !wasOn { mark(.recordingStarted) }
        noteRecording(state)
    }

    private func noteRecording(_ state: RecordingState) {
        guard case .finished(let files, let failure) = state, var notes else { return }
        let new = files.filter { !notes.recordings.contains($0) }
        if new.isEmpty, failure == nil, !files.isEmpty { return }
        notes.recordings += new
        if let failure {
            if !notes.recordingInterrupted { mark(.recordingFailed, failure.rawValue) }
            notes.recordingInterrupted = true
            // 空きが無いなど。同じ失敗をくり返さない。
            notes.wantsRecording = false
        } else {
            mark(.recordingStopped)
        }
        self.notes = notes
    }

    // MARK: 映像と音に渡すもの

    /// いま映す場面。端末・遠隔設定で使えないものは外す。保存した場面は変えない。
    func shownScene() -> Scene? {
        let all = scenes.value
        let opening = status.value.opening ? all.opening.flatMap { opening in all.scenes.first { $0.id == opening.sceneId } } : nil
        guard var scene = opening ?? all.active else { return nil }
        let config = remote.value
        scene.layers.removeAll { layer in
            if let feature = layer.feature, !config.isOn(feature) { return true }
            if case .cameraPip = layer { return !parts.engine.capabilities.frontAndBackTogether }
            return false
        }
        if !config.isOn(.motion) {
            scene.layers = scene.layers.map { layer in
                guard case .text(var text) = layer else { return layer }
                text.motion = .none
                return .text(text)
            }
        }
        if let trialPip {
            scene = scene.changingPip {
                var pip = $0
                pip.frame = trialPip
                return pip
            }
        }
        return scene
    }

    func wantedAudio() -> AudioControls {
        let setting = settings.value
        let status = status.value
        let tracks = remote.value.isOn(.bgm) ? (setting.bgm?.assetIds ?? []).compactMap(assets.resolve) : []
        return AudioControls(
            micMuted: status.micMuted || status.mutedByCall,
            micGain: setting.mix.mic,
            bgm: tracks.isEmpty ? nil : setting.bgm.map {
                BgmSettings(tracks: tracks, volume: $0.volume, loop: $0.loop, duckWhileSpeaking: $0.duckWhileSpeaking)
            },
            alertVolume: setting.mix.alert,
            playlistVolume: setting.mix.playlist,
            feedVolume: [.externalCamera: setting.mix.externalCamera, .screen: setting.mix.screen],
            inputId: remote.value.isOn(.externalMic) ? setting.microphoneId : nil,
            noiseReduction: setting.noiseReduction && remote.value.isOn(.noiseReduction)
        )
    }

    /// 読むコメント。配信キーだけの配信でも、公開の配信の URL を入れてあれば読める。
    func wantedChat() -> String? {
        let status = status.value
        guard remote.value.isOn(.chat) else { return nil }
        if status.stage == .live, let id = status.broadcast?.liveChatId { return id }
        return remote.value.isOn(.publicChat) ? status.publicLive?.liveChatId : nil
    }

    private func pushOverlay() {
        guard let chat = parts.chat else { return }
        let now = parts.clock.monotonicMs()
        // オープニングのあいだは、使っている場面ではなく、いま映している場面に合わせる。
        let scene = picture.value.scene
        let (comments, nextMs) = commentOverlay.shown(chat.display.value.events, on: scene?.comments, nowMs: now)
        parts.engine.setOverlay(OverlayContent(
            pinnedComment: chat.pinned.value, alert: alerts.current.value, comments: comments, reaction: reaction
        ))
        picture.send(PictureInput(scene: scene, comments: comments))
        overlayWake?.cancel()
        overlayWake = nextMs.map { at in
            spawn { [self] in
                guard (try? await parts.clock.sleep(ms: max(at - now, 250))) != nil else { return }
                await pushOverlay()
            }
        }
    }

    private var pinnedExpiry: Task<Void, Never>?

    /// 固定したコメントを、決めた長さで外す（F-26）。
    private func schedulePinnedExpiry() {
        pinnedExpiry?.cancel()
        guard let chat = parts.chat, let id = chat.pinned.value?.id, let hideAfterMs = picture.value.scene?.pinnedComment?.hideAfterMs else { return }
        pinnedExpiry = spawn { [self] in
            guard (try? await parts.clock.sleep(ms: hideAfterMs)) != nil else { return }
            if chat.pinned.value?.id == id { chat.unpin() }
        }
    }

    /// オープニング（F-22）。決めた長さだけ流して、使っている場面に移る。
    private func startOpening() {
        // 向きが違う・いまの場面と同じ・場面が消えているときは流さない。
        let all = scenes.value
        guard remote.value.isOn(.playlist), let opening = all.opening, opening.sceneId != all.activeSceneId,
              all.scenes.contains(where: { $0.id == opening.sceneId && $0.orientation == settings.value.orientation })
        else { return }
        let end = parts.clock.monotonicMs() + opening.durationMs
        update { $0.openingEndsAtMs = end }
        openingJob = spawn { [self] in
            guard (try? await parts.clock.sleep(ms: opening.durationMs)) != nil else { return }
            await skipOpening()
        }
    }

    /// オープニングをやめて、本編に移る。
    public func skipOpening() {
        openingJob?.cancel()
        openingJob = nil
        update { $0.openingEndsAtMs = nil }
    }

    func usedEffects() -> EffectSettings { trialEffects ?? shownEffects }
}

/// 変えたら、映りを開き直すもの。
private struct PreviewSetting: Equatable {
    let orientation: Orientation
    let quality: QualityTarget
    let hevc: Bool
    let keyFrameSec: Int

    init(_ settings: AppSettings) {
        orientation = settings.orientation
        quality = settings.quality
        hevc = settings.hevc
        keyFrameSec = settings.keyFrameSec
    }
}
