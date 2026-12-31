import Foundation
import LiveCore
import LiveStream
import Synchronization

/// `DefaultLiveEngine` が使う部品。`LiveMedia` が Apple の枠組みで作ったものを、試験では偽物を渡す。
public struct EngineParts: Sendable {
    public var cameras: any CameraDriver
    public var renderer: any VideoRenderer
    public var videoEncoders: any VideoEncoderFactory
    public var audioEncoders: any AudioEncoderFactory
    public var painter: any ArtworkPainter
    public var media: any MediaReader
    public var mic: any MicSource
    public var speech: any SpeechRecognition
    public var decoders: any DecoderFactory
    /// 映像の仕事の列。時刻の元も兼ねる。
    public var videoQueue: any WorkQueue
    /// 絵を起こす列と、外からの映像を復号する列。
    public var paintQueue: any WorkQueue
    public var feedQueue: any WorkQueue
    /// 顔の補正（F-05）。使えない版では nil。
    public var faces: FaceParts?
    /// カメラのほかの、端末の力。
    public var limits: Limits
    /// 裏に回ったら true、戻ったら false を知らせる。いまの状態も1度知らせる。
    public var watchBackground: @Sendable (_ onChange: @escaping @Sendable (Bool) -> Void) -> Void
    /// 同じ回線の機器から見える、この端末の住所。
    public var addresses: @Sendable () -> [String]
    public var makeListener: @Sendable () -> any ByteListener
    /// 端末の画面（F-20）。使えない版では nil。
    public var screen: ScreenAccess?

    public struct ScreenAccess: Sendable {
        /// 画面を撮る拡張との、共有の置き場。
        public var directory: URL
        /// この端末の中からだけつなげる待ち受け。
        public var makeListener: @Sendable () -> any ByteListener

        public init(directory: URL, makeListener: @escaping @Sendable () -> any ByteListener) {
            self.directory = directory
            self.makeListener = makeListener
        }
    }

    public struct Limits: Sendable {
        public var maxFps: Int
        public var maxResolution: Resolution

        public init(maxFps: Int, maxResolution: Resolution) {
            self.maxFps = maxFps
            self.maxResolution = maxResolution
        }
    }

    public init(
        cameras: any CameraDriver, renderer: any VideoRenderer, videoEncoders: any VideoEncoderFactory, audioEncoders: any AudioEncoderFactory,
        painter: any ArtworkPainter, media: any MediaReader, mic: any MicSource, speech: any SpeechRecognition, decoders: any DecoderFactory,
        videoQueue: any WorkQueue, paintQueue: any WorkQueue, feedQueue: any WorkQueue, limits: Limits,
        watchBackground: @escaping @Sendable (_ onChange: @escaping @Sendable (Bool) -> Void) -> Void,
        addresses: @escaping @Sendable () -> [String], makeListener: @escaping @Sendable () -> any ByteListener,
        faces: FaceParts? = nil, screen: ScreenAccess? = nil
    ) {
        self.cameras = cameras
        self.renderer = renderer
        self.videoEncoders = videoEncoders
        self.audioEncoders = audioEncoders
        self.painter = painter
        self.media = media
        self.mic = mic
        self.speech = speech
        self.decoders = decoders
        self.videoQueue = videoQueue
        self.paintQueue = paintQueue
        self.feedQueue = feedQueue
        self.limits = limits
        self.watchBackground = watchBackground
        self.addresses = addresses
        self.makeListener = makeListener
        self.faces = faces
        self.screen = screen
    }
}

/// `LiveEngine` の本物。ここにあるのは、始める・止めるの順番と、設定の置き場だけ。映像は `VideoPipeline`、音は `SoundEngine` が持つ。
public final class DefaultLiveEngine: LiveEngine {
    /// 利用者と自動制御が決めたこと。準備の前に渡された値も、準備ができたら効く。
    private struct State {
        var scene = Scene(id: "", name: "")
        var overlay = OverlayContent()
        var effects = EffectSettings()
        var original: Float = 0
        var camera = CameraControls()
        var audio = AudioControls()
        var standby = StandbyPicture.standard
        var pictures: [String: LayerPicture] = [:]
        var quality: QualityState?
        var captionsOn = false
        var caption: String?

        var config: EngineConfig?
        var pipeline: VideoPipeline?
        var sound: SoundEngine?
        var preview: (any PreviewOutput)?
        var background = false
        var board = ProblemBoard()
        var bgmFailed = false
        var cameraStatus: ThermalStatus?
        var heldInset: HeldInset?
        var recorder: Recorder?
        var statsTask: Task<Void, Never>?
    }

    private let parts: EngineParts
    private let clock: any LiveClock
    private let assets: any AssetResolver
    private let store = Mutex(State())
    /// 始める・止めるは1つずつ。
    private let turn = Turn()
    private let hub: SinkHub
    private let keyAsk: KeyAsk
    private let feeds: [FeedSource: EncodedFeed]
    private let receiver: ExternalCamera
    private let screenReceiver: ScreenReceiver?
    private let captions: Captions

    private let stateSource = StateSource(EngineState.idle)
    private let problemSource = StateSource(EngineProblems())
    private let statsSource = StateSource(EngineStats())
    private let recordingSource = StateSource(RecordingState.off)
    private let captionSource = StateSource(CaptionState.off)
    private let inputSource = StateSource([AudioInput]())
    private let externalSource = StateSource(ExternalCameraState.off)

    public var state: StateValue<EngineState> { stateSource.state }
    public var problems: StateValue<EngineProblems> { problemSource.state }
    public var stats: StateValue<EngineStats> { statsSource.state }
    public var recording: StateValue<RecordingState> { recordingSource.state }
    public var captionState: StateValue<CaptionState> { captionSource.state }
    public var audioInputs: StateValue<[AudioInput]> { inputSource.state }
    public var externalCamera: StateValue<ExternalCameraState> { externalSource.state }

    public init(assets: any AssetResolver, clock: any LiveClock, parts: EngineParts) {
        self.assets = assets
        self.clock = clock
        self.parts = parts
        let keyAsk = KeyAsk()
        self.keyAsk = keyAsk
        hub = SinkHub { keyAsk.ask() }
        let feed = EncodedFeed(decoders: parts.decoders, queue: parts.feedQueue)
        let screenFeed = EncodedFeed(decoders: parts.decoders, queue: parts.feedQueue)
        feeds = [.externalCamera: feed, .screen: screenFeed]
        screenReceiver = parts.screen.map {
            ScreenReceiver(feed: screenFeed, clock: clock, directory: $0.directory, makeListener: $0.makeListener)
        }
        receiver = ExternalCamera(feed: feed, clock: clock, makeListener: parts.makeListener, addresses: parts.addresses, source: externalSource)
        let relay = CaptionRelay()
        captions = Captions(speech: parts.speech, clock: clock, source: captionSource, setTap: relay.setTap, show: relay.show)
        relay.connect(self)
        parts.mic.watch { [inputSource] in inputSource.send($0) }
        parts.watchBackground { [weak self] in self?.setBackground($0) }
    }

    deinit { store.withLock { $0.statsTask?.cancel() } }

    public var capabilities: EngineCapabilities {
        EngineCapabilities(
            cameras: parts.cameras.cameras, frontAndBackTogether: parts.cameras.frontAndBackTogether, hevc: parts.videoEncoders.supportsHevc,
            maxFps: parts.limits.maxFps, maxResolution: parts.limits.maxResolution, captions: parts.speech.isAvailable
        )
    }

    // MARK: - 始める・止める

    public func prepare(_ config: EngineConfig) async {
        await turn.run { [self] in
            await tearDown()
            stateSource.send(.preparing)
            guard parts.cameras.hasPermission, parts.mic.hasPermission else { return stateSource.send(.failed(.permission)) }
            let pipeline = store.withLock { state in
                state.config = config
                state.quality = config.quality
                state.board.clear()
                let settings = VideoSettings(
                    scene: state.scene, overlay: Self.overlay(state), effects: state.effects, original: state.original, controls: state.camera,
                    quality: config.quality, standby: state.standby, pictures: state.pictures, feeds: feeds
                )
                let pipeline = VideoPipeline(
                    parts: VideoParts(
                        cameras: parts.cameras, renderer: parts.renderer, encoders: parts.videoEncoders, painter: parts.painter, media: parts.media,
                        assets: assets, queue: parts.videoQueue, worker: parts.paintQueue, faces: parts.faces,
                        epochMs: { [clock] in clock.epochMs() }
                    ),
                    config: config, settings: settings, hub: hub
                ) { [weak self] in self?.onVideo($0) }
                pipeline.setBackground(state.background)
                if let preview = state.preview { pipeline.attach(preview) }
                state.pipeline = pipeline
                let sound = SoundEngine(
                    .init(mic: parts.mic, encoders: parts.audioEncoders, media: parts.media, nowNs: { [queue = parts.videoQueue] in queue.nowNs }),
                    .init(
                        onFormat: hub.onAudioFormat, onFrame: hub.onFrame, onProblem: { [weak self] in self?.setProblem($0, $1) },
                        onBgmFailed: { [weak self] failed in self?.store.withLock { $0.bgmFailed = failed } }
                    )
                )
                state.sound = sound
                Self.syncSound(state, feeds)
                state.statsTask = Task { [weak self, clock] in
                    var last = (at: clock.monotonicMs(), captured: Int64(0), encoded: Int64(0))
                    while !Task.isCancelled {
                        try? await clock.sleep(ms: 1_000)
                        self?.report(&last)
                    }
                }
                return pipeline
            }
            keyAsk.target(pipeline)
            syncCaptions()
            // 待っているあいだに、続けられない失敗が出ていることがある。
            if let failure = await pipeline.awaitReady() { return await fail(failure) }
            if stateSource.value == .preparing { stateSource.send(.ready) }
        }
    }

    public func release() async {
        await turn.run { [self] in
            await tearDown()
            // 見比べている途中で閉じても、次に開いたときに直す前の顔を出さない。
            store.withLock { $0.original = 0 }
            stateSource.send(.idle)
        }
    }

    public func start() async throws {
        try await turn.run { [self] in
            switch stateSource.value {
            case .ready: break
            case .failed, .running: return
            case .idle, .preparing: throw ContractError("準備してから始める")
            }
            guard let (pipeline, sound, config) = store.withLock({ state in
                state.pipeline.flatMap { p in state.sound.flatMap { s in state.config.map { (p, s, $0) } } }
            }) else { return }
            hub.reset()
            pipeline.resetCounts()
            let startNs = parts.videoQueue.nowNs
            sound.update { $0.session = .init(startNs: startNs, bitrateKbps: config.audioBitrateKbps) }
            let startedAtMs = clock.monotonicMs()
            // 開けなかったときも、映像の側がやり直し続ける。続けられなければ `.failed` になる。
            await pipeline.startEncoding(startNs: startNs)
            if stateSource.value == .ready { stateSource.send(.running(startedAtMs: startedAtMs)) }
        }
    }

    public func stop() async {
        await turn.run { [self] in
            guard stateSource.value.isRunning else { return }
            await stopEncoding()
            if stateSource.value.isRunning { stateSource.send(.ready) }
        }
    }

    private func stopEncoding() async {
        let (pipeline, sound) = store.withLock { ($0.pipeline, $0.sound) }
        await pipeline?.stopEncoding()
        sound?.update { $0.session = nil }
        await stopRecording()
        hub.reset()
    }

    private func tearDown() async {
        let (pipeline, sound, stats) = store.withLock { ($0.pipeline, $0.sound, $0.statsTask) }
        guard pipeline != nil || sound != nil else { return }
        await stopEncoding()
        stats?.cancel()
        keyAsk.target(nil)
        store.withLock { state in
            state.pipeline = nil
            state.sound = nil
            state.statsTask = nil
            state.config = nil
        }
        await pipeline?.close()
        await sound?.close()
        store.withLock { state in
            state.board.clear()
            state.bgmFailed = false
            state.cameraStatus = nil
            state.heldInset = nil
        }
        problemSource.send(EngineProblems())
        statsSource.send(EngineStats())
        syncCaptions()
    }

    private func fail(_ failure: EngineFailure) async {
        await tearDown()
        stateSource.send(.failed(failure))
    }

    // MARK: - 知らせ

    private func onVideo(_ event: VideoPipeline.Event) {
        switch event {
        case .problem(let place, let failure): setProblem(place, failure)
        case .cameraPressure(let status): store.withLock { $0.cameraStatus = status }
        case .heldInset(let held): store.withLock { $0.heldInset = held }
        case .alertSound(let file, let volume): store.withLock { $0.sound }?.playAlert(file, volume: volume)
        case .screen(let shape): screenReceiver?.set(shape)
        case .playlistAudio(let source): store.withLock { $0.sound }?.update { $0.playlist = source }
        case .fatal(let failure):
            Task { [self] in
                await turn.run { [self] in
                    // 準備の途中なら、待っている側が片づける。
                    if stateSource.value.isRunning || stateSource.value == .ready { await fail(failure) }
                }
            }
        }
    }

    private func setProblem(_ place: String, _ failure: EngineFailure?) {
        // 錠の中で知らせまで済ませる。外で知らせると、古い値が後から出ることがある。
        store.withLock { state in
            guard state.pipeline != nil else { return }
            state.board.set(place, failure)
            problemSource.send(state.board.active)
        }
    }

    private func report(_ last: inout (at: Int64, captured: Int64, encoded: Int64)) {
        let nowMs = clock.monotonicMs()
        guard let (pipeline, sound, bgmFailed, status, heldInset) = store.withLock({ state in
            state.pipeline.map { ($0, state.sound, state.bgmFailed, state.cameraStatus, state.heldInset) }
        }) else { return }
        let counts = pipeline.takeCounts()
        let seconds = Float(max(nowMs - last.at, 1)) / 1_000
        // 始めたときに数え直すので、減ることがある。
        func rate(_ now: Int64, _ before: Int64) -> Float { Float(now < before ? now : now - before) / seconds }
        statsSource.send(EngineStats(
            capturedFps: rate(counts.captured, last.captured), encodedFps: rate(counts.encoded, last.encoded), droppedFrames: counts.dropped,
            composeMsP95: counts.composeMsP95, micPeak: sound?.micPeak ?? 0, bgmFailed: bgmFailed, cameraStatus: status,
            heldInset: heldInset
        ))
        last = (nowMs, counts.captured, counts.encoded)
    }

    private func setBackground(_ on: Bool) {
        store.withLock { state in
            state.background = on
            state.pipeline?.setBackground(on)
        }
    }

    // MARK: - 設定

    /// 値を置いて、動いていれば映像の側にも伝える。渡す順が入れ替わらないように、錠の中で伝える。
    private func change(_ edit: (inout State) -> Void, _ video: @escaping @Sendable (inout VideoSettings) -> Void) {
        store.withLock { state in
            edit(&state)
            state.pipeline?.update(video)
        }
    }

    public func setScene(_ scene: Scene) {
        change({ state in
            state.scene = scene
            let ids = Set(scene.layers.map(\.id))
            state.pictures = state.pictures.filter { ids.contains($0.key) }
            Self.syncSound(state, feeds)
        }, { settings in
            settings.scene = scene
            let ids = Set(scene.layers.map(\.id))
            settings.pictures = settings.pictures.filter { ids.contains($0.key) }
        })
        syncCaptions()
    }

    public func setOverlay(_ content: OverlayContent) { changeOverlay { $0.overlay = content } }

    private func changeOverlay(_ edit: (inout State) -> Void) {
        store.withLock { state in
            edit(&state)
            let content = Self.overlay(state)
            state.pipeline?.update { $0.overlay = content }
        }
    }

    private static func overlay(_ state: State) -> OverlayContent {
        var content = state.overlay
        content.caption = state.caption
        return content
    }

    public func setPicture(_ picture: LayerPicture?, forLayer id: String) { change({ $0.pictures[id] = picture }, { $0.pictures[id] = picture }) }

    public func setStandby(_ picture: StandbyPicture) { change({ $0.standby = picture }, { $0.standby = picture }) }

    public func setEffects(_ effects: EffectSettings) { change({ $0.effects = effects }, { $0.effects = effects }) }

    public func showOriginal(_ share: Float) {
        let share = min(max(share, 0), 1)
        change({ $0.original = share }, { $0.original = share })
    }

    public func setCameraControls(_ controls: CameraControls) { change({ $0.camera = controls }, { $0.controls = controls }) }

    public func setAudioControls(_ controls: AudioControls) {
        store.withLock { state in
            state.audio = controls
            Self.syncSound(state, feeds)
        }
    }

    public func applyQuality(_ quality: QualityState) {
        change({ state in
            state.quality = quality
            Self.syncSound(state, feeds)
        }, { $0.quality = quality })
        syncCaptions()
    }

    /// 外の音は、その映像が場面に出ているあいだだけ混ぜる。
    private static func syncSound(_ state: State, _ feeds: [FeedSource: EncodedFeed]) {
        let sounds = feeds.filter { state.scene.shows($0.key) }.mapValues { $0.sound as any PcmSource }
        let allowed = state.quality?.thermalLevel.allows(.noiseReduction) ?? true
        state.sound?.update { wanted in
            wanted.controls = state.audio
            wanted.feeds = sounds
            wanted.allowsNoiseReduction = allowed
        }
    }

    public func attachPreview(_ surface: any PreviewSurface) {
        guard let output = surface as? any PreviewOutput else { return }
        store.withLock { state in
            state.preview = output
            state.pipeline?.attach(output)
        }
    }

    public func detachPreview(_ surface: any PreviewSurface) {
        store.withLock { state in
            if state.preview === surface { state.preview = nil }
            state.pipeline?.detach(surface)
        }
    }

    public func addSink(_ sink: any EncodedFrameSink & AnyObject) { hub.add(sink) }

    public func removeSink(_ sink: any EncodedFrameSink & AnyObject) { hub.remove(sink) }

    public func requestKeyFrame() { keyAsk.ask() }

    // MARK: - 字幕・外部カメラ

    public func setCaptions(_ on: Bool) {
        store.withLock { $0.captionsOn = on }
        syncCaptions()
    }

    private func syncCaptions() {
        store.withLock { state in
            // マイクを開いていないあいだは、認識も始めない。
            let allowed = state.sound != nil && (state.quality?.thermalLevel.allows(.captions) ?? true)
            captions.set(on: state.captionsOn, scene: state.scene, allowed: allowed)
        }
    }

    fileprivate func setCaption(_ text: String?) {
        changeOverlay { $0.caption = text }
    }

    fileprivate func setTap(_ tap: (@Sendable ([Float]) -> Void)?) { store.withLock { $0.sound }?.update { $0.tap = tap } }

    public func setExternalCamera(_ passphrase: Secret?) { receiver.set(passphrase) }

    // MARK: - 録画

    public func startRecording(_ config: RecordingConfig) {
        store.withLock { state in
            guard stateSource.value.isRunning, state.recorder == nil else { return }
            let recorder = Recorder(config: config, clock: clock) { [weak self] recording in self?.onRecording(recording) }
            state.recorder = recorder
            hub.add(recorder)
        }
    }

    private func onRecording(_ recording: RecordingState) {
        recordingSource.send(recording)
        // 自分で終えた（空きが無い・書けない）。
        guard case .finished = recording else { return }
        if let recorder = store.withLock({ state in
            defer { state.recorder = nil }
            return state.recorder
        }) { hub.remove(recorder) }
    }

    public func stopRecording() async {
        guard let recorder = store.withLock({ $0.recorder }) else { return }
        hub.remove(recorder)
        await recorder.stop()
        store.withLock { if $0.recorder === recorder { $0.recorder = nil } }
    }
}

/// キーフレームの頼み先。受け手の置き場は映像の側より先に作るので、間に挟む。
private final class KeyAsk: Sendable {
    private let pipeline = Mutex<VideoPipeline?>(nil)

    func target(_ next: VideoPipeline?) { pipeline.withLock { $0 = next } }

    func ask() { pipeline.withLock { $0 }?.requestKeyFrame() }
}

/// 字幕からエンジンへの戻り道。
private final class CaptionRelay: @unchecked Sendable {
    private let lock = NSLock()
    private weak var engine: DefaultLiveEngine?

    func connect(_ engine: DefaultLiveEngine) { lock.withLock { self.engine = engine } }

    private var current: DefaultLiveEngine? { lock.withLock { engine } }

    @Sendable func setTap(_ tap: (@Sendable ([Float]) -> Void)?) { current?.setTap(tap) }

    @Sendable func show(_ text: String?) { current?.setCaption(text) }
}

/// 待つ処理を、頼まれた順に1つずつ行う。
private final class Turn: Sendable {
    private let last = Mutex<Task<Void, Never>?>(nil)

    func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let task = last.withLock { last in
            let before = last
            let task = Task {
                await before?.value
                return try await work()
            }
            last = Task { _ = await task.result }
            return task
        }
        return try await task.value
    }

    func run(_ work: @escaping @Sendable () async -> Void) async {
        let task = last.withLock { last in
            let before = last
            let task = Task {
                await before?.value
                await work()
            }
            last = task
            return task
        }
        await task.value
    }
}
