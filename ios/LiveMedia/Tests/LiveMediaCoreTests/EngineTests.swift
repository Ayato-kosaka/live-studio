import Foundation
import LiveCore
import LiveStream
import LiveStreamTesting
import Synchronization
import Testing
@testable import LiveMediaCore

private final class QuietSpeech: SpeechRecognition {
    let isAvailable = false
    func start(onText: @escaping @Sendable (String) -> Void, onEnd: @escaping @Sendable () -> Void) throws -> any SpeechSession { throw EngineFailure.microphone }
}

private struct NoDecoders: DecoderFactory {
    func openVideo(
        _ format: VideoFormat, onOutput: @escaping @Sendable ((image: any MediaImage, ptsUs: Int64)?) -> Void
    ) throws -> any VideoDecoding { throw EngineFailure.feed }
    func openAudio(_ format: AudioFormat) throws -> any AudioDecoding { throw EngineFailure.feed }
}

private final class Sink: EncodedFrameSink {
    let frames = Collected<EncodedFrame>()
    func onVideoFormat(_ format: VideoFormat) {}
    func onAudioFormat(_ format: AudioFormat) {}
    func onFrame(_ frame: EncodedFrame) { frames.append(frame) }
}

/// 映像の列は手で進め、音のスレッドは本物の時間で動く。
private final class Rig: Sendable {
    let world = World()
    let cameras = FakeCameras()
    let mic = FakeMic()
    let encoders = FakeEncoders()
    let background = Mutex<(@Sendable (Bool) -> Void)?>(nil)
    let engine: DefaultLiveEngine

    init(screenIn directory: URL? = nil) {
        let world = world
        let background = Box()
        engine = DefaultLiveEngine(assets: NoAssets(), clock: world, parts: EngineParts(
            cameras: cameras, renderer: FakeRenderer(world), videoEncoders: encoders, audioEncoders: FakeAudioEncoders(), painter: FakePainter(),
            media: FakeMedia(), mic: mic, speech: QuietSpeech(), decoders: NoDecoders(), videoQueue: world, paintQueue: world, feedQueue: world,
            limits: .init(maxFps: 60, maxResolution: .p1440), watchBackground: { change in background.value.withLock { $0 = change } },
            addresses: { ["192.0.2.1"] }, makeListener: { PosixByteListener() },
            screen: directory.map { EngineParts.ScreenAccess(directory: $0) { PosixByteListener() } }
        ))
        self.background.withLock { $0 = background.value.withLock { $0 } }
    }

    private final class Box: Sendable { let value = Mutex<(@Sendable (Bool) -> Void)?>(nil) }

    func shoot(_ ms: Int64) {
        let end = world.nowNs + ms * 1_000_000
        while world.nowNs < end {
            cameras.shoot(world.nowNs)
            mic.send(1_600, world.nowNs)
            world.advance(33)
        }
    }

    /// 音のスレッドと集計は本物の時間で動くので、撮り続けながら待つ。
    func shoot(until met: () -> Bool) async -> Bool {
        for _ in 0..<2_000 {
            if met() { return true }
            shoot(100)
            try? await Task.sleep(for: .milliseconds(10))
        }
        return met()
    }

    func prepare(_ q: QualityState = quality()) async throws {
        let config = try EngineConfig(orientation: .portrait, quality: q)
        try await world.finish(stepMs: 50) { [engine] in await engine.prepare(config) }
    }

    func start() async throws { try await world.finish { [engine] in try await engine.start() } }
    func stop() async throws { try await world.finish(stepMs: 10) { [engine] in await engine.stop() } }
    func release() async throws { try await world.finish(stepMs: 10) { [engine] in await engine.release() } }
}

@Suite(.serialized)
struct EngineTests {
    @Test func 準備して始めて止めて_もう一度始められる() async throws {
        let rig = Rig()
        #expect(rig.engine.capabilities == EngineCapabilities(
            cameras: rig.cameras.cameras, frontAndBackTogether: true, hevc: true, maxFps: 60, maxResolution: .p1440, captions: false
        ))
        await #expect(throws: ContractError.self) { try await rig.start() }
        // 準備の前に渡した場面も、準備ができたら効く。
        rig.engine.setScene(Scene(id: "s", name: "s", layers: [.camera(.init(id: "camera", facing: .front))]))
        try await rig.prepare()
        #expect(rig.engine.state.value == .ready)
        #expect(rig.cameras.state.withLock { $0.request?.plan } == CameraPlan(main: .front))
        for _ in 0..<2 {
            let sink = Sink()
            rig.engine.addSink(sink)
            let startedAtMs = rig.world.monotonicMs()
            try await rig.start()
            #expect(rig.engine.state.value == .running(startedAtMs: startedAtMs))
            #expect(await rig.shoot { sink.frames.all.contains { $0.kind == .audio } })
            #expect(sink.frames.all.first?.isKeyFrame == true && sink.frames.all.first?.kind == .video)
            #expect(await rig.shoot { rig.engine.stats.value.encodedFps > 20 })
            try await rig.stop()
            #expect(rig.engine.state.value == .ready)
            rig.engine.removeSink(sink)
        }
        try await rig.release()
        #expect(rig.engine.state.value == .idle)
        #expect(rig.cameras.state.withLock { $0.onEvent == nil } && rig.mic.state.withLock { $0.onSamples == nil })
    }

    @Test func 画面の拡張を待つのは_場面に画面を出した配信のあいだだけ() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("engine-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func link() -> ScreenLink? { ScreenLink.read(from: directory) }
        let rig = Rig(screenIn: directory)
        try await rig.prepare()
        try await rig.start()
        rig.shoot(500)
        #expect(link() == nil)
        rig.engine.setScene(Scene(id: "s", name: "s", layers: [.feed(.init(id: "screen", source: .screen))]))
        #expect(await rig.shoot { link()?.isShown == true })
        #expect(link()?.width == 1_080)
        try await rig.stop()
        #expect(await rig.shoot { link() == nil })
        try await rig.release()
    }

    @Test func 許可が無ければ理由を出し_とれたら準備できる() async throws {
        let rig = Rig()
        rig.mic.state.withLock { $0.permission = false }
        try await rig.prepare()
        #expect(rig.engine.state.value == .failed(.permission))
        rig.mic.state.withLock { $0.permission = true }
        try await rig.prepare()
        #expect(rig.engine.state.value == .ready)
        try await rig.release()
    }

    @Test func 続けられない失敗は状態に出し_準備し直せる() async throws {
        let rig = Rig()
        try await rig.prepare()
        try await rig.start()
        rig.shoot(500)
        rig.encoders.state.withLock { $0.refuses = { _ in true } }
        rig.encoders.current?.breakDown()
        #expect(await rig.shoot { rig.engine.state.value == .failed(.encoder) })
        // 失敗のあとの開始は、何もせずに返る。
        try await rig.start()
        #expect(rig.engine.state.value == .failed(.encoder))
        rig.encoders.state.withLock { $0.refuses = { _ in false } }
        try await rig.prepare()
        #expect(rig.engine.state.value == .ready && rig.engine.problems.value.active.isEmpty)
        try await rig.release()
    }

    @Test func 裏に回っても走り続け_戻れば直る() async throws {
        let rig = Rig()
        try await rig.prepare()
        try await rig.start()
        rig.shoot(1_000)
        rig.background.withLock { $0 }?(true)
        rig.world.advance(1_000)
        #expect(rig.engine.state.value.isRunning && rig.engine.problems.value.active.contains(.background))
        rig.background.withLock { $0 }?(false)
        rig.shoot(500)
        #expect(!rig.engine.problems.value.active.contains(.background))
        try await rig.release()
    }

    @Test func 走っているあいだだけ録画でき_止めれば閉じる() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("engine-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let rig = Rig()
        try await rig.prepare()
        rig.engine.startRecording(RecordingConfig(directory: dir, minFreeBytes: 0))
        #expect(rig.engine.recording.value == .off)
        try await rig.start()
        rig.engine.startRecording(RecordingConfig(directory: dir, minFreeBytes: 0))
        #expect(await rig.shoot { if case .on(_, let bytes, _, _) = rig.engine.recording.value { bytes > 0 } else { false } })
        try await rig.stop()
        guard case .finished(let files, let failure) = rig.engine.recording.value else { throw EngineFailure.encoder }
        #expect(files.count == 1 && failure == nil)
        try await rig.release()
    }

    @Test func 同じ回線の機器の映像を受ける口を開け閉めできる() async throws {
        let rig = Rig()
        rig.engine.setExternalCamera(Secret("TESTKEY9"))
        for _ in 0..<3_000 where rig.engine.externalCamera.value == .off { try await Task.sleep(for: .milliseconds(10)) }
        guard case .waiting(let urls, nil) = rig.engine.externalCamera.value else { throw EngineFailure.feed }
        #expect(urls.count == 1 && urls[0].hasPrefix("rtmp://192.0.2.1:193") && urls[0].hasSuffix("/live"))
        #expect(!"\(rig.engine.externalCamera.value)".contains("TESTKEY9"))
        rig.engine.setExternalCamera(nil)
        for _ in 0..<3_000 where rig.engine.externalCamera.value != .off {
            rig.world.advance(5_000)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(rig.engine.externalCamera.value == .off)
    }
}
