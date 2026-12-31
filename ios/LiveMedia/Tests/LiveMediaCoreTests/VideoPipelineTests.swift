import Foundation
import LiveCore
import Synchronization
import Testing
@testable import LiveMediaCore

private let camera = Layer.camera(.init(id: "camera"))
private let ns: Int64 = 1_000_000

/// 受け手に届いたもの。
private final class Sink: EncodedFrameSink {
    struct State {
        var formats: [VideoFormat] = []
        var frames: [EncodedFrame] = []
    }

    let state = Mutex(State())

    func onVideoFormat(_ format: VideoFormat) { state.withLock { $0.formats.append(format) } }
    func onAudioFormat(_ format: AudioFormat) {}
    func onFrame(_ frame: EncodedFrame) { if frame.kind == .video { state.withLock { $0.frames.append(frame) } } }

    var frames: [EncodedFrame] { state.withLock { $0.frames } }
    var formats: [VideoFormat] { state.withLock { $0.formats } }
}

private func label(_ frame: EncodedFrame?) -> String { frame.map { String(decoding: $0.data.dropFirst(5), as: UTF8.self) } ?? "" }

private struct Rig {
    let world = World()
    let cameras = FakeCameras()
    let renderer: FakeRenderer
    let encoders = FakeEncoders()
    let painter = FakePainter()
    let sink = Sink()
    let hub: SinkHub
    let pipeline: VideoPipeline
    let events = Collected<VideoPipeline.Event>()

    init(
        _ scene: Scene = Scene(id: "s", name: "s"), quality q: QualityState = quality(), codec: VideoCodec = .h264,
        prepare: (FakeCameras, FakeEncoders, FakePainter) -> Void = { _, _, _ in }, settings edit: (inout VideoSettings) -> Void = { _ in }
    ) {
        renderer = FakeRenderer(world)
        prepare(cameras, encoders, painter)
        let box = AskBox()
        hub = SinkHub { box.pipeline.withLock { $0 }?.requestKeyFrame() }
        var settings = VideoSettings(scene: scene, quality: q)
        edit(&settings)
        let events = events
        pipeline = VideoPipeline(
            parts: VideoParts(
                cameras: cameras, renderer: renderer, encoders: encoders, painter: painter, media: FakeMedia(), assets: NoAssets(), queue: world,
                worker: world, epochMs: { 1_798_632_000_000 }
            ),
            config: try! EngineConfig(orientation: .portrait, quality: q, codec: codec), settings: settings, hub: hub
        ) { events.append($0) }
        box.pipeline.withLock { $0 = pipeline }
        hub.add(sink)
        hub.onAudioFormat(audioFormat())
        world.advance()
    }

    private final class AskBox: Sendable { let pipeline = Mutex<VideoPipeline?>(nil) }

    var heldInsets: [HeldInset?] { events.all.compactMap { if case .heldInset(let held) = $0 { .some(held) } else { nil } } }

    /// カメラから30fpsで届き続ける。
    func run(_ ms: Int64) {
        let end = world.nowNs + ms * ns
        while world.nowNs < end {
            cameras.shoot(world.nowNs)
            world.advance(33)
        }
    }

    func start() async throws {
        try await world.finish { [pipeline, world] in await pipeline.startEncoding(startNs: world.nowNs) }
    }

    func problems() -> [String: EngineFailure] {
        var now: [String: EngineFailure] = [:]
        for case .problem(let place, let failure) in events.all { now[place] = failure }
        return now
    }

    /// 拡張に頼んだ形。
    var shapes: [ScreenShape?] { events.all.compactMap { if case .screen(let shape) = $0 { .some(shape) } else { nil } } }

    var isFatal: Bool { events.all.contains { if case .fatal = $0 { true } else { false } } }

    func set(_ change: @escaping @Sendable (inout VideoSettings) -> Void) {
        pipeline.update(change)
        world.advance()
    }
}

struct VideoPipelineTests {
    @Test func カメラのコマが30fpsで符号化されキーフレームは2秒ごとに入る() async throws {
        let rig = Rig()
        rig.run(200)
        try await rig.start()
        rig.run(10_000)
        let frames = rig.sink.frames
        #expect((290...305).contains(frames.count), "\(frames.count)")
        #expect(frames.first?.isKeyFrame == true)
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.ptsUs < $1.ptsUs })
        let keys = frames.filter(\.isKeyFrame).map(\.ptsUs)
        #expect(zip(keys, keys.dropFirst()).allSatisfy { $1 - $0 <= 2_100_000 && $1 - $0 >= 1_900_000 })
        #expect(rig.encoders.state.withLock { $0.opened.first } == VideoSpec(width: 1_080, height: 1_920, fps: 30, bitrateKbps: 6_000, keyFrameIntervalSec: 2, codec: .h264))
        #expect(label(frames.last) == "BACK")
        #expect(rig.problems().isEmpty)
    }

    @Test func カメラが止まっても最後の画を同じ間隔で出し続け_開き直す() async throws {
        let rig = Rig()
        rig.run(500)
        try await rig.start()
        rig.run(1_000)
        rig.cameras.emit(.problem(.back, .cameraBusy))
        let before = rig.sink.frames.count
        rig.world.advance(4_000)
        #expect((110...125).contains(rig.sink.frames.count - before), "\(rig.sink.frames.count - before)")
        #expect(rig.problems()["camera-BACK"] == .cameraBusy)
        #expect(rig.cameras.state.withLock { $0.restarts } == 0)
        rig.world.advance(3_000)
        #expect(rig.cameras.state.withLock { $0.restarts } == 1)
        rig.cameras.emit(.problem(.back, nil))
        rig.run(1_000)
        #expect(rig.problems().isEmpty)
    }

    @Test func 解像度が変わったら符号化器だけを替え_新しい形のキーフレームから渡す() async throws {
        let rig = Rig()
        rig.run(200)
        try await rig.start()
        rig.run(1_000)
        rig.set { $0.quality = quality(.p720, kbps: 3_000) }
        rig.run(1_000)
        #expect(rig.sink.formats.map(\.width) == [1_080, 720])
        let frames = rig.sink.frames
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.ptsUs < $1.ptsUs && $1.ptsUs - $0.ptsUs < 110_000 })
        #expect(rig.cameras.state.withLock { $0.request?.shortSide } == 720)
        // ビットレートとコマ数だけなら、作り直さない。
        let opened = rig.encoders.state.withLock { $0.opened.count }
        let current = try #require(rig.encoders.current)
        rig.set { $0.quality = quality(.p720, fps: 24, kbps: 2_000) }
        rig.run(3_000)
        #expect(rig.encoders.current === current && current.bitrates == [2_000])
        #expect(rig.encoders.state.withLock { $0.opened.count } == opened)
        let last = rig.sink.frames.suffix(48)
        #expect((1_950_000...2_050_000).contains(try #require(last.last).ptsUs - (try #require(last.first)).ptsUs))
    }

    @Test func HEVCで1コマも出てこなければふつうの画質に下げて始め直す() async throws {
        let rig = Rig(quality: quality(.p1440, fps: 60), codec: .hevc, prepare: { _, encoders, _ in
            encoders.state.withLock { $0.mute = { $0.codec == .hevc } }
        })
        rig.run(200)
        try await rig.start()
        rig.run(4_000)
        let used = try #require(rig.encoders.current).spec
        #expect(used.codec == .h264 && used.fps == 30 && used.width == 1_080)
        #expect(rig.sink.frames.first?.isKeyFrame == true)
        #expect(!rig.isFatal)
    }

    @Test func 符号化器が開けなければ間を空けてやり直し_続くなら止める() async throws {
        let failing = Mutex(true)
        let rig = Rig(prepare: { _, encoders, _ in encoders.state.withLock { $0.refuses = { _ in failing.withLock { $0 } } } })
        rig.run(200)
        try await rig.start()
        #expect(rig.problems()["video-encoder"] == .encoder)
        rig.run(700)
        failing.withLock { $0 = false }
        rig.run(1_000)
        #expect(rig.problems()["video-encoder"] == nil && !rig.sink.frames.isEmpty)

        failing.withLock { $0 = true }
        rig.encoders.current?.breakDown()
        rig.run(5_000)
        #expect(rig.isFatal)
        let count = rig.sink.frames.count
        rig.run(1_000)
        #expect(rig.sink.frames.count == count)
    }

    @Test func 途中で壊れても作り直して同じ時刻の続きから出す() async throws {
        let rig = Rig()
        rig.run(200)
        try await rig.start()
        rig.run(1_000)
        let old = try #require(rig.encoders.current)
        old.fails = true
        rig.run(1_000)
        let now = try #require(rig.encoders.current)
        #expect(now !== old && now.spec.codec == .h264 && now.spec.width == 1_080)
        let frames = rig.sink.frames
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.ptsUs < $1.ptsUs })
        #expect(rig.problems().isEmpty)
    }

    @Test func 裏に回ると待機の画を同じ配信のまま続け_戻るとカメラに戻る() async throws {
        let rig = Rig()
        rig.run(200)
        try await rig.start()
        rig.run(3_000)
        let before = rig.sink.frames.count
        rig.pipeline.setBackground(true)
        // 裏では、カメラも GPU も符号化器も動かない。
        rig.renderer.state.withLock { $0.mode = .suspended }
        rig.world.advance()
        #expect(rig.problems()["background"] == .background)
        #expect(rig.encoders.state.withLock { $0.live.isEmpty })
        let jobs = rig.renderer.state.withLock { $0.jobs.count }
        rig.world.advance(20_000)
        #expect(rig.renderer.state.withLock { $0.jobs.count } == jobs, "裏で GPU を使っている")
        let away = Array(rig.sink.frames.dropFirst(before))
        #expect((590...605).contains(away.count), "\(away.count)")
        #expect(away.first?.isKeyFrame == true)
        #expect(away.allSatisfy { label($0).contains("しばらくお待ちください") && !label($0).contains("BACK") })
        let keys = away.filter(\.isKeyFrame).map(\.ptsUs)
        #expect(zip(keys, keys.dropFirst()).allSatisfy { $1 - $0 <= 2_050_000 })

        rig.renderer.state.withLock { $0.mode = .fine }
        rig.pipeline.setBackground(false)
        rig.world.advance(200)
        let returning = rig.sink.frames.count
        #expect(rig.sink.frames.last.map(label)?.contains("BACK") == false, "戻った直後に、古いカメラの絵を出している")
        rig.run(1_000)
        #expect(rig.sink.frames.count > returning)
        #expect(label(rig.sink.frames.last) == "BACK")
        #expect(rig.problems().isEmpty)
        let all = rig.sink.frames
        #expect(zip(all, all.dropFirst()).allSatisfy { $0.ptsUs < $1.ptsUs && $1.ptsUs - $0.ptsUs < 200_000 })
        // 形が替わるたびに、キーフレームから始まる。
        let first = try #require(all.dropFirst(before + away.count).first)
        #expect(first.isKeyFrame)
    }

    @Test func 裏では画面の拡張の映像をそのまま流し_途切れたら待機の画に戻す() async throws {
        let feed = FakeFeed()
        let screen = Layer.feed(.init(id: "screen", frame: .full, source: .screen))
        let shown = Scene(id: "s", name: "s", layers: [camera, screen])
        let rig = Rig(shown, settings: { $0.feeds = [.screen: feed] })
        rig.run(200)
        #expect(rig.shapes.isEmpty, "配信の前から拡張を待っている")
        try await rig.start()
        rig.run(3_000)
        #expect(rig.shapes == [ScreenShape(width: 1_080, height: 1_920, fps: 30, bitrateKbps: 6_000, codec: .h264, isShown: true)])
        #expect(feed.onRelay.withLock { $0 } == nil, "表にいるのに、そのまま流している")
        rig.pipeline.setBackground(true)
        rig.world.advance(500)
        #expect(rig.problems()["background"] == .background)

        func pass(_ ms: Int64, from: Int = 0) {
            for i in from..<from + Int(ms / 33) {
                let data = Data([0, 0, 0, 1, i % 30 == 0 ? 0x65 : 0x41]) + Data("screen".utf8)
                let frame = try! EncodedFrame(kind: .video, data: data, ptsUs: Int64(i) * 33_000, isKeyFrame: i % 30 == 0)
                feed.onRelay.withLock { $0 }?(.frame(frame, videoFormat(1_080, 1_920), atNs: rig.world.nowNs))
                rig.world.advance(33)
            }
        }
        // キーフレームが来るまでは、待機の画のまま。
        pass(660, from: 10)
        #expect(label(rig.sink.frames.last).contains("しばらくお待ちください"))
        let before = rig.sink.frames.count
        pass(5_000)
        let passed = rig.sink.frames.dropFirst(before)
        #expect((145...156).contains(passed.count), "\(passed.count)")
        #expect(passed.dropFirst(2).allSatisfy { label($0) == "screen" })
        #expect(rig.problems().isEmpty)
        #expect(rig.encoders.state.withLock { $0.live.isEmpty }, "裏で符号化器を使っている")

        feed.onRelay.withLock { $0 }?(.lost)
        rig.world.advance(1_000)
        #expect(rig.problems()["background"] == .background)
        #expect(label(rig.sink.frames.last).contains("しばらくお待ちください"))
        pass(1_000)
        #expect(label(rig.sink.frames.last) == "screen")
        // 場面から外したら、画面を流さない。受け口は、配信が終わるまで残す。
        rig.set { $0.scene = Scene(id: "t", name: "t", layers: [camera]) }
        rig.world.advance(500)
        #expect(label(rig.sink.frames.last).contains("しばらくお待ちください"))
        #expect(rig.shapes.last??.isShown == false)
        rig.set { $0.scene = shown }
        rig.pipeline.setBackground(false)
        rig.run(1_000)
        #expect(label(rig.sink.frames.last).contains("BACK") && rig.problems().isEmpty)
        let times = rig.sink.frames.map(\.ptsUs)
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 && $1 - $0 < 200_000 })
        try await rig.world.finish { [pipeline = rig.pipeline] in await pipeline.stopEncoding() }
        #expect(rig.shapes.count > 1 && rig.shapes.last! == nil)
    }

    @Test func 待機の画は解像度と絵が変わったら作り直し_符号化器は同時に2つまで() async throws {
        let rig = Rig()
        rig.run(200)
        try await rig.start()
        rig.run(2_000)
        rig.set {
            $0.quality = quality(.p720)
            $0.standby = .asset("wait.png")
        }
        rig.run(3_000)
        rig.pipeline.setBackground(true)
        rig.world.advance(1_000)
        #expect(rig.sink.formats.last?.width == 720)
        #expect(label(rig.sink.frames.last) == "solid:#FF14171C,image:wait.png")
        #expect(rig.encoders.state.withLock { $0.most } == 2)
    }

    @Test func 読めない待機の画像なら暗い地だけを出す() async throws {
        let rig = Rig(settings: { $0.standby = .asset("broken") })
        rig.run(200)
        try await rig.start()
        rig.run(1_000)
        rig.pipeline.setBackground(true)
        rig.world.advance(500)
        #expect(label(rig.sink.frames.last) == "solid:#FF14171C")
    }

    @Test func 裏にいるあいだに始めたら_戻ったときに映像が始まる() async throws {
        let rig = Rig()
        rig.run(200)
        rig.pipeline.setBackground(true)
        rig.world.advance()
        try await rig.start()
        rig.world.advance(1_000)
        #expect(rig.problems()["background"] == .background && rig.sink.frames.isEmpty)
        rig.pipeline.setBackground(false)
        rig.run(1_000)
        #expect(rig.sink.frames.first?.isKeyFrame == true && rig.problems().isEmpty)
    }

    @Test func カメラのオフでカメラを閉じて待機の画を出し_入れたら戻る() async throws {
        let rig = Rig()
        rig.run(200)
        try await rig.start()
        rig.run(500)
        rig.set { $0.controls.off = true }
        rig.world.advance(1_000)
        #expect(rig.cameras.state.withLock { $0.request?.plan } == CameraPlan())
        #expect(label(rig.sink.frames.last).contains("しばらくお待ちください"))
        #expect(rig.problems().isEmpty)
        rig.set { $0.controls.off = false }
        rig.run(500)
        #expect(label(rig.sink.frames.last) == "BACK")
    }

    @Test func 前後を同時に映し_対応しない端末では主のカメラだけ() async throws {
        let scene = Scene(id: "s", name: "s", layers: [camera, .cameraPip(.init(id: "pip", frame: Frame(x: 0.6, y: 0.6, width: 0.3, height: 0.3), cornerRadius: 1))])
        let rig = Rig(scene)
        rig.run(200)
        try await rig.start()
        rig.run(2_000)
        let job = try #require(rig.renderer.lastJob)
        #expect(job.labels == ["BACK", "FRONT"])
        #expect(near(job.items[1].cornerRadius, 0.3 * 1_080 / 2, 0.1))

        let single = Rig(scene, prepare: { cameras, _, _ in cameras.state.withLock { $0.together = false } })
        single.run(200)
        #expect(single.cameras.state.withLock { $0.request?.plan } == CameraPlan(main: .back))
    }

    @Test func 熱いあいだは小窓のカメラを閉じ_最後のコマを写真として出す() throws {
        let pip = Layer.cameraPip(.init(id: "pip", frame: Frame(x: 0.6, y: 0.6, width: 0.3, height: 0.3)))
        let rig = Rig(Scene(id: "s", name: "s", layers: [camera, pip]))
        let screen = FakePreview()
        rig.pipeline.attach(screen)
        rig.run(500)
        #expect(rig.renderer.lastJob?.labels == ["BACK", "FRONT"])
        rig.set { $0.quality.thermalLevel = .hot }
        #expect(rig.cameras.state.withLock { $0.request?.plan } == CameraPlan(main: .back))
        rig.run(500)
        #expect(rig.renderer.lastJob?.labels == ["BACK", "FRONT"])
        // 冷めたら、動く映像に戻す。
        rig.set { $0.quality.thermalLevel = .warm }
        #expect(rig.cameras.state.withLock { $0.request?.plan } == CameraPlan(main: .back, pip: .front))
        // 熱いあいだに小窓を外したら、写真も残さない。
        rig.set { $0.quality.thermalLevel = .hot }
        rig.set { $0.scene.layers = [camera] }
        rig.run(200)
        #expect(rig.renderer.lastJob?.labels == ["BACK"])
        #expect(screen.state.withLock { $0.shown } > 0)
        #expect(rig.heldInsets == [.photo, nil, .photo, nil])
    }

    @Test func 熱いまま始めたら_写真にするコマが無いと知らせる() {
        var hot = quality()
        hot.thermalLevel = .hot
        let pip = Layer.cameraPip(.init(id: "pip", frame: Frame(x: 0.6, y: 0.6, width: 0.3, height: 0.3)))
        let rig = Rig(Scene(id: "s", name: "s", layers: [camera, pip]), quality: hot)
        rig.run(200)
        #expect(rig.heldInsets == [.missing])
        rig.set { $0.quality.thermalLevel = .normal }
        #expect(rig.heldInsets == [.missing, nil])
    }

    @Test func 触った場所をカメラの絵の中の位置に直して1度だけ頼む() throws {
        let rig = Rig(Scene(id: "s", name: "s", layers: [.camera(.init(id: "camera", facing: .front, mirrored: true))]))
        rig.run(200)
        rig.set { $0.controls.focus = FocusPoint(x: 0.25, y: 0.5) }
        let at = try #require(rig.cameras.state.withLock { $0.request?.focusAt })
        #expect(near(at.x, 0.75, 1e-3) && near(at.y, 0.5, 1e-3))
        rig.set { $0.controls.focus = nil }
        #expect(rig.cameras.state.withLock { $0.request?.focusAt } == nil)
    }

    @Test func GPUが詰まったら積まずに捨て_失敗が続けば止める() async throws {
        let rig = Rig()
        rig.run(200)
        try await rig.start()
        rig.run(200)
        rig.renderer.state.withLock { $0.mode = .stuck }
        let before = rig.renderer.state.withLock { $0.jobs.count }
        rig.run(1_000)
        #expect(rig.renderer.state.withLock { $0.jobs.count } - before == 2)
        #expect(rig.pipeline.takeCounts().dropped >= 25)
        rig.renderer.state.withLock { state in
            state.mode = .failing
            state.stuck.forEach { $0(.failed) }
        }
        rig.run(200)
        #expect(rig.problems()["renderer"] == .gpu && !rig.isFatal)
        rig.renderer.state.withLock { $0.mode = .fine }
        rig.run(200)
        #expect(rig.problems()["renderer"] == nil)
        rig.renderer.state.withLock { $0.mode = .failing }
        rig.run(1_000)
        #expect(rig.isFatal)
    }

    @Test func 誰も見ていないあいだは描かず_プレビューは熱で間引いて止められる() async throws {
        let rig = Rig()
        rig.run(1_000)
        #expect(rig.renderer.state.withLock { $0.jobs.isEmpty })
        let preview = FakePreview()
        rig.pipeline.attach(preview)
        rig.run(1_000)
        #expect((28...32).contains(preview.state.withLock { $0.shown }))
        rig.set { $0.quality = quality(preview: .reduced) }
        let before = preview.state.withLock { $0.shown }
        rig.run(2_000)
        #expect((18...22).contains(preview.state.withLock { $0.shown } - before))
        rig.set { $0.quality = quality(preview: .off) }
        rig.run(100)
        let stopped = preview.state.withLock { $0.shown }
        let jobs = rig.renderer.state.withLock { $0.jobs.count }
        rig.run(1_000)
        #expect(preview.state.withLock { $0.shown } == stopped && preview.state.withLock { $0.cleared } == 1)
        #expect(rig.renderer.state.withLock { $0.jobs.count } == jobs, "見せないのに GPU を使っている")
        rig.pipeline.detach(preview)
        rig.world.advance()
    }

    /// 見比べているあいだも、視聴者には直した絵だけが届く。
    @Test func 直す前の絵は手元だけに出す() async throws {
        let rig = Rig(Scene(id: "s", name: "s", layers: [camera]), settings: { $0.effects = EffectSettings { $0.brightness = 0.5 } })
        let screen = FakePreview()
        rig.pipeline.attach(screen)
        try await rig.start()
        rig.set { $0.original = 0.25 }
        rig.run(500)
        let half = try #require(screen.last.withLock { $0 })
        #expect(half.isComparison && half.color == nil && half.items.count == 2)
        let rest = try #require(half.items.last)
        #expect(rest.image.width == half.width && rest.position.map(0, 0) == (-0.5, 1) && rest.uv.map(0, 0) == (0.25, 0) && rest.uv.map(1, 1) == (1, 1))
        #expect(rig.sink.frames.count > 10 && rig.sink.frames.allSatisfy { !label($0).contains("canvas") }, "見比べる絵が配信に出た")
        rig.set { $0.original = 1 }
        rig.run(500)
        #expect(screen.last.withLock { $0?.items.count } == 1)
        rig.set { $0.original = 0 }
        rig.run(200)
        #expect(screen.last.withLock { $0?.isComparison } == false)
    }

    @Test func 外の映像は場面に出ているあいだだけ開き_切れたら消す() async throws {
        let feed = FakeFeed()
        let layer = Layer.feed(.init(id: "f", frame: Frame(x: 0, y: 0, width: 1, height: 0.5), source: .externalCamera))
        let rig = Rig(settings: { $0.feeds = [.externalCamera: feed] })
        rig.run(200)
        try await rig.start()
        #expect(feed.state.withLock { $0.opens } == 0)
        rig.set { $0.scene = Scene(id: "s", name: "s", layers: [camera, layer]) }
        #expect(feed.state.withLock { $0.opens } == 1)
        feed.emit(.frame(FakeImage(1_920, 1_080, "goods"), SourceShape(width: 1_920, height: 1_080, rotationDeg: 0, mirrored: false)))
        rig.run(200)
        #expect(label(rig.sink.frames.last) == "BACK,goods")
        feed.emit(.lost(true))
        rig.run(200)
        #expect(label(rig.sink.frames.last) == "BACK" && rig.problems()["feed-EXTERNAL_CAMERA"] == .feed)
        feed.emit(.lost(false))
        feed.emit(.frame(FakeImage(1_920, 1_080, "goods"), SourceShape(width: 1_920, height: 1_080, rotationDeg: 0, mirrored: false)))
        rig.run(200)
        #expect(label(rig.sink.frames.last) == "BACK,goods" && rig.problems().isEmpty)
        rig.set { $0.scene = Scene(id: "s", name: "s") }
        #expect(feed.state.withLock { $0.closes } == 1)
    }

    @Test func 動く画像は毎秒15回までで_熱で止まれば静止画になり復号も止まる() async throws {
        let scene = Scene(id: "s", name: "s", layers: [camera, .image(.init(id: "i", frame: .full, assetId: "dance"))])
        let rig = Rig(scene, prepare: { _, _, painter in painter.animations.delays.withLock { $0["dance"] = [20, 20, 20, 20, 20, 20, 20, 20] } })
        rig.run(500)
        try await rig.start()
        rig.run(2_000)
        #expect(label(rig.sink.frames.last).hasPrefix("BACK,dance#"))
        let shown = rig.sink.frames.suffix(30).map(label)
        let changes = zip(shown, shown.dropFirst()).count { $0 != $1 }
        #expect((10...15).contains(changes), "\(changes)")
        rig.set { $0.quality = quality(level: .hot) }
        rig.run(200)
        #expect(label(rig.sink.frames.last) == "BACK,image:dance")
        let decoded = rig.painter.animations.decoded.withLock { $0["dance"] ?? 0 }
        rig.run(1_000)
        #expect(rig.painter.animations.decoded.withLock { $0["dance"] ?? 0 } == decoded)
    }

    @Test func 絵は変わったときだけ起こし_画面の側の絵はそのまま重ねる() async throws {
        let text = Layer.text(.init(id: "t", frame: Frame(x: 0, y: 0, width: 1, height: 0.1), text: "旅"))
        let qr = Layer.qr(.init(id: "q", frame: Frame(x: 0, y: 0.5, width: 0.2, height: 0.2), content: "https://example.com"))
        let picture = try LayerPicture(width: 1, height: 1, bgra: Data("QR!!".utf8))
        let rig = Rig(Scene(id: "s", name: "s", layers: [camera, text, qr]))
        rig.run(200)
        try await rig.start()
        rig.run(1_000)
        #expect(label(rig.sink.frames.last) == "BACK,text:旅")
        rig.set { $0.pictures["q"] = picture }
        rig.run(200)
        #expect(label(rig.sink.frames.last) == "BACK,text:旅,QR!!")
        rig.set { $0.pictures["q"] = nil }
        rig.run(200)
        #expect(label(rig.sink.frames.last) == "BACK,text:旅")
    }

    @Test func 通知が届いたら1度だけ音を鳴らし_別の人の通知を混ぜない() async throws {
        let alert = Layer.alert(.init(id: "a", frame: Frame(x: 0, y: 0, width: 1, height: 0.2), soundAssetId: "bell.m4a"))
        let rig = Rig(Scene(id: "s", name: "s", layers: [camera, alert]))
        rig.run(200)
        try await rig.start()
        @Sendable func member(_ name: String) -> SupportEvent? {
            SupportEvent(.newMember(.init(id: name, publishedAtMs: 0, author: ChatAuthor(channelId: name, displayName: name))))
        }
        rig.set { $0.overlay.alert = member("ひとり目") }
        rig.run(500)
        #expect(label(rig.sink.frames.last).contains("ひとり目"))
        rig.set { $0.overlay.alert = member("ふたり目") }
        rig.run(500)
        #expect(label(rig.sink.frames.last).contains("ふたり目"))
        let sounds = rig.events.all.filter { if case .alertSound = $0 { true } else { false } }
        #expect(sounds.count == 2)
    }

    @Test func 閉じたあとは何も動かず_次の準備を妨げない() async throws {
        let rig = Rig()
        rig.run(200)
        try await rig.start()
        rig.run(500)
        try await rig.world.finish { [pipeline = rig.pipeline] in
            await pipeline.stopEncoding()
            await pipeline.close()
        }
        let (jobs, frames) = (rig.renderer.state.withLock { $0.jobs.count }, rig.sink.frames.count)
        rig.world.advance(10_000)
        #expect(rig.renderer.state.withLock { $0.jobs.count } == jobs && rig.sink.frames.count == frames)
        #expect(rig.encoders.state.withLock { $0.live.isEmpty })
        #expect(rig.cameras.state.withLock { $0.closed } == 1)
        _ = try await rig.world.finish { [pipeline = rig.pipeline] in await pipeline.awaitReady() }
    }

    @Test func 準備は最初の絵で済み_許可が無ければ理由を返し_届かなくても5秒で進む() async throws {
        let rig = Rig()
        rig.cameras.shoot(rig.world.nowNs)
        let quick = try await rig.world.finish { [pipeline = rig.pipeline] in await pipeline.awaitReady() }
        #expect(quick == nil)

        let denied = Rig()
        denied.cameras.emit(.problem(.back, .permission))
        let refused = try await denied.world.finish { [pipeline = denied.pipeline] in await pipeline.awaitReady() }
        #expect(refused == .permission)

        let silent = Rig()
        let from = silent.world.nowNs
        let late = try await silent.world.finish(stepMs: 100) { [pipeline = silent.pipeline] in await pipeline.awaitReady() }
        #expect(late == nil)
        #expect((4_900...5_600).contains((silent.world.nowNs - from) / ns))
    }
}

struct CameraPlanTests {
    @Test func 場面に無いカメラは開かない() {
        let both: Set<CameraFacing> = [.back, .front]
        let pip = Layer.cameraPip(.init(id: "p", frame: .full))
        func plan(_ layers: [Layer], together: Bool = true, off: Bool = false, _ available: Set<CameraFacing>? = nil) -> CameraPlan {
            CameraPlan(Scene(id: "s", name: "s", layers: layers), available: available ?? both, together: together, off: off)
        }
        #expect(plan([]) == CameraPlan())
        #expect(plan([camera]) == CameraPlan(main: .back))
        #expect(plan([camera, pip]) == CameraPlan(main: .back, pip: .front))
        #expect(plan([camera, pip], together: false) == CameraPlan(main: .back))
        #expect(plan([camera, pip], off: true) == CameraPlan())
        #expect(plan([camera, pip], [.front]) == CameraPlan(main: .front))
        #expect(plan([pip]) == CameraPlan())
    }

    @Test func 足りるうちでいちばん小さく遅い撮り方を選ぶ() throws {
        let formats = [
            CameraFormat(width: 4_032, height: 3_024, maxFps: 30),
            CameraFormat(width: 3_840, height: 2_160, maxFps: 30),
            CameraFormat(width: 1_920, height: 1_080, maxFps: 60, supportsMultiCam: true),
            CameraFormat(width: 1_920, height: 1_080, maxFps: 30, supportsMultiCam: true),
            CameraFormat(width: 1_920, height: 1_440, maxFps: 60, isBinned: true, supportsMultiCam: true),
            CameraFormat(width: 1_280, height: 720, maxFps: 60, isBinned: true, supportsMultiCam: true),
        ]
        func pick(_ side: Int, _ fps: Int, multi: Bool = false) -> Int? { CameraChoices.format(formats, shortSide: side, fps: fps, multiCam: multi) }
        #expect(pick(1_080, 30) == 3)
        #expect(pick(1_080, 60) == 2)
        #expect(pick(720, 30) == 5)
        #expect(pick(1_440, 30) == 1)
        // 60コマの1440pは無いので、出せる中でいちばん細かいものにする。
        #expect(pick(1_440, 60) == 2)
        #expect(pick(1_440, 30, multi: true) == 3)
        #expect(CameraChoices.format([], shortSide: 720, fps: 30, multiCam: false) == nil)
        #expect(CameraChoices.format([CameraFormat(width: 640, height: 480, maxFps: 24)], shortSide: 720, fps: 30, multiCam: false) == 0)
    }

    @Test func 前後同時は小窓から先に落とし主の画を後まで守る() {
        let steps = CameraChoices.multiCamSteps(shortSide: 1_080, fps: 60)
        #expect(steps.first == MultiCamStep(mainShortSide: 1_080, mainFps: 60, pipShortSide: 720, pipFps: 30))
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0.pipShortSide * $0.pipFps >= $1.pipShortSide * $1.pipFps && $0.mainShortSide >= $1.mainShortSide })
        #expect(steps[1].mainShortSide == 1_080)
        #expect(Set(CameraChoices.multiCamSteps(shortSide: 480, fps: 24).map(\.mainShortSide)) == [480])
    }

    @Test func 手で決めた露出は端末の範囲に収め_コマ数を落とすシャッターにしない() throws {
        func manual(_ controls: CameraControls) -> (iso: Float, shutterSec: Double)? {
            CameraChoices.exposure(controls, isoRange: 32...3_072, shutterRange: 0.000_02...1, currentIso: 200, currentShutterSec: 0.01, fps: 30)
        }
        #expect(manual(CameraControls()) == nil)
        let iso = try #require(manual(CameraControls(iso: 9_999)))
        #expect(iso.iso == 3_072 && iso.shutterSec == 0.01)
        let slow = try #require(manual(CameraControls(shutterSec: 0.5)))
        #expect(slow.iso == 200 && abs(slow.shutterSec - 1.0 / 30) < 1e-9)
    }

    @Test func 白の倍率は範囲に収めても色の比を変えない() {
        let gains = CameraChoices.whiteBalanceGains(red: 0.5, green: 1, blue: 2, max: 8)
        #expect(near(gains.red, 1) && near(gains.green, 2) && near(gains.blue, 4))
        let high = CameraChoices.whiteBalanceGains(red: 1, green: .nan, blue: 20, max: 4)
        #expect(high.green == 1 && high.blue == 4)
    }

    @Test func 広く撮るときだけ別のカメラを開く() {
        #expect(CameraChoices.lens(zoom: 0.5, hasUltraWide: true) == (true, 1))
        #expect(CameraChoices.lens(zoom: 0.75, hasUltraWide: true) == (true, 1.5))
        #expect(CameraChoices.lens(zoom: 1, hasUltraWide: true) == (false, 1))
        #expect(CameraChoices.lens(zoom: 0.5, hasUltraWide: false) == (false, 1))
        #expect(CameraChoices.lens(zoom: 3, hasUltraWide: true) == (false, 3))
    }

    @Test func 裏に回ったための中断は知らせず_取り上げられたら知らせる() {
        #expect((1...6).map { CameraInterruption.failure(reason: $0) } == [nil] + Array(repeating: .cameraBusy, count: 5))
    }

    @Test func 同じ不具合が2か所で起きても片方が直っただけで消さない() {
        var board = ProblemBoard()
        board.set("camera-BACK", .camera)
        board.set("camera-FRONT", .camera)
        board.set("camera-BACK", nil)
        #expect(board.active.active == [.camera])
        board.set("camera-FRONT", nil)
        #expect(board.active.active.isEmpty)
    }
}
