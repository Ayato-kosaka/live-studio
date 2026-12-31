import Foundation
import LiveCore
import LiveMediaCore
import LiveStream
import Synchronization

// 進行の試験のための仮の部品。カメラも通信も使わない。

final class FakeEngine: LiveEngine {
    struct Told {
        var config: EngineConfig?
        var scene: Scene?
        var overlay = OverlayContent()
        var effects = EffectSettings()
        var original: Float = 0
        var camera = CameraControls()
        var audio = AudioControls()
        var quality: QualityState?
        var standby = StandbyPicture.standard
        var captions = false
        var pictures: [String: LayerPicture] = [:]
        var sinks: [any EncodedFrameSink & AnyObject] = []
        var externalKey: Secret?
        var recordingConfig: RecordingConfig?
        var prepared: [EngineConfig] = []

        /// 次の準備を、順に失敗させる。
        var prepareFailures: [EngineFailure] = []
        /// 始めた直後に、これから何回失敗するか。
        var failuresAfterStart = 0
        /// 準備にかかる時間。
        var prepareMs: Int64 = 0
    }

    let clock: any LiveClock
    let told = Mutex(Told())
    let stateSource = StateSource(EngineState.idle)
    let problemsSource = StateSource(EngineProblems())
    let statsSource = StateSource(EngineStats())
    let recordingSource = StateSource(RecordingState.off)
    let captionSource = StateSource(CaptionState.off)
    let inputsSource = StateSource<[AudioInput]>([])
    let externalSource = StateSource(ExternalCameraState.off)
    let capabilities: EngineCapabilities

    var state: StateValue<EngineState> { stateSource.state }
    var problems: StateValue<EngineProblems> { problemsSource.state }
    var stats: StateValue<EngineStats> { statsSource.state }
    var recording: StateValue<RecordingState> { recordingSource.state }
    var captionState: StateValue<CaptionState> { captionSource.state }
    var audioInputs: StateValue<[AudioInput]> { inputsSource.state }
    var externalCamera: StateValue<ExternalCameraState> { externalSource.state }

    init(clock: any LiveClock, capabilities: EngineCapabilities = FakeEngine.able) {
        self.clock = clock
        self.capabilities = capabilities
    }

    static let able = EngineCapabilities(
        cameras: [
            CameraCapabilities(facing: .back, minZoom: 0.5, maxZoom: 8, minExposureEv: -2, maxExposureEv: 2, hasTorch: true, hasStabilization: true),
            CameraCapabilities(facing: .front, minZoom: 1, maxZoom: 4, minExposureEv: -2, maxExposureEv: 2),
        ],
        frontAndBackTogether: true, hevc: true, maxFps: 60, maxResolution: .p1440, captions: true
    )

    func prepare(_ config: EngineConfig) async {
        stateSource.send(.preparing)
        let (failure, ms) = told.withLock { told in
            told.config = config
            told.quality = config.quality
            told.prepared.append(config)
            return (told.prepareFailures.isEmpty ? nil : told.prepareFailures.removeFirst(), told.prepareMs)
        }
        if ms > 0 { try? await clock.sleep(ms: ms) }
        stateSource.send(failure.map(EngineState.failed) ?? .ready)
    }

    func release() async {
        await stop()
        stateSource.send(.idle)
    }

    func attachPreview(_ surface: any PreviewSurface) {}
    func detachPreview(_ surface: any PreviewSurface) {}
    func addSink(_ sink: any EncodedFrameSink & AnyObject) { told.withLock { $0.sinks.append(sink) } }
    func removeSink(_ sink: any EncodedFrameSink & AnyObject) { told.withLock { $0.sinks.removeAll { $0 === sink } } }

    func start() async throws {
        if case .failed = state.value { return }
        guard state.value == .ready else { throw ContractError("準備していない") }
        let fails = told.withLock { told in
            defer { told.failuresAfterStart = max(told.failuresAfterStart - 1, 0) }
            return told.failuresAfterStart > 0
        }
        stateSource.send(fails ? .failed(.gpu) : .running(startedAtMs: clock.monotonicMs()))
    }

    func stop() async {
        guard state.value.isRunning else { return }
        await stopRecording()
        stateSource.send(.ready)
    }

    func setScene(_ scene: Scene) { told.withLock { $0.scene = scene } }
    func setOverlay(_ content: OverlayContent) { told.withLock { $0.overlay = content } }
    func setPicture(_ picture: LayerPicture?, forLayer id: String) { told.withLock { $0.pictures[id] = picture } }
    func setStandby(_ picture: StandbyPicture) { told.withLock { $0.standby = picture } }
    func setEffects(_ effects: EffectSettings) { told.withLock { $0.effects = effects } }
    func showOriginal(_ share: Float) { told.withLock { $0.original = share } }
    func setCameraControls(_ controls: CameraControls) { told.withLock { $0.camera = controls } }
    func setAudioControls(_ controls: AudioControls) { told.withLock { $0.audio = controls } }
    func setCaptions(_ on: Bool) { told.withLock { $0.captions = on } }
    func setExternalCamera(_ passphrase: Secret?) { told.withLock { $0.externalKey = passphrase } }
    func applyQuality(_ quality: QualityState) { told.withLock { $0.quality = quality } }
    func requestKeyFrame() {}

    func startRecording(_ config: RecordingConfig) {
        told.withLock { $0.recordingConfig = config }
        recordingSource.send(.on(startedAtMs: clock.monotonicMs(), bytes: 0, part: 1, remainingSec: 3 * 3_600))
    }

    func stopRecording() async {
        guard case .on = recording.value, let directory = told.withLock({ $0.recordingConfig?.directory }) else { return }
        recordingSource.send(.finished(files: [directory.appendingPathComponent("recording-1.mp4")], failure: nil))
    }
}

final class FakePublisher: StreamPublisher {
    struct Told {
        var delayMs: Int64 = 0
        var drained = 0
        /// 次につなぐときの結果。nil ならつながる。
        var nextFailure: PublishFailure?
        /// これから何回続けて断るか。
        var refusals = 0
        /// つながらないまま、試し続ける。
        var neverConnect = false
        var target: PublishTarget?
        var starts = 0
        var networkChanges = 0
        var closed = false
    }

    private let clock: any LiveClock
    let told: Mutex<Told>
    let stateSource = StateSource(PublishState.idle)
    let statsSource: StateSource<PublishStats>
    let keyFrameRequests: AsyncStream<Void>
    private let requests: AsyncStream<Void>.Continuation

    var state: StateValue<PublishState> { stateSource.state }
    var stats: StateValue<PublishStats> { statsSource.state }

    init(clock: any LiveClock, failure: PublishFailure?, neverConnect: Bool) {
        self.clock = clock
        told = Mutex(Told(nextFailure: failure, neverConnect: neverConnect))
        statsSource = StateSource(PublishStats(network: NetworkInput(atMs: 0, connected: false, queuedMs: 0, queuedBytes: 0, sentKbps: 0)))
        (keyFrameRequests, requests) = AsyncStream.makeStream()
    }

    func start(_ target: PublishTarget, policy: ReconnectPolicy) throws {
        switch state.value {
        case .idle, .failed: break
        default: throw ContractError("既に始まっている")
        }
        enum Next { case refuse, lose, connect, buffer, fail(PublishFailure) }
        let next = told.withLock { told -> Next in
            told.target = target
            told.starts += 1
            if told.closed { return .fail(.gaveUp) }
            if told.refusals > 0 {
                told.refusals -= 1
                return .refuse
            }
            if told.neverConnect { return .lose }
            defer { told.nextFailure = nil }
            return told.nextFailure.map(Next.fail) ?? (told.delayMs > 0 ? .buffer : .connect)
        }
        switch next {
        case .refuse:
            stateSource.send(.connecting)
            stateSource.send(.failed(.rejected))
        case .lose: lose()
        case .connect: connected()
        case .buffer: stateSource.send(.delayed)
        case .fail(let failure): stateSource.send(.failed(failure))
        }
    }

    func connected(reconnects: Int = 0) {
        let now = clock.monotonicMs()
        stateSource.send(.live(sinceMs: now, reconnects: reconnects))
        statsSource.send(PublishStats(network: NetworkInput(atMs: now, connected: true, queuedMs: 40, queuedBytes: 30_000, sentKbps: 6_100)))
    }

    func lose() {
        let now = clock.monotonicMs()
        stateSource.send(.reconnecting(lostAtMs: now, attempt: 1, nextAttemptAtMs: now + 1_000, cause: .network))
        statsSource.send(PublishStats(network: NetworkInput(atMs: now, connected: false, queuedMs: 0, queuedBytes: 0, sentKbps: 0)))
    }

    func onNetworkChanged() { told.withLock { $0.networkChanges += 1 } }
    func stop() async { stateSource.send(.idle) }
    func setDelay(ms: Int64) { told.withLock { $0.delayMs = ms } }
    func drainDelay() async { told.withLock { $0.drained += 1 } }
    func close() {
        told.withLock { $0.closed = true }
        requests.finish()
    }

    func onVideoFormat(_ format: VideoFormat) {}
    func onAudioFormat(_ format: AudioFormat) {}
    func onFrame(_ frame: EncodedFrame) {}
}
