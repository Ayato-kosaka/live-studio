import Foundation
import LiveCore
import LiveCoreTesting
import LiveStream
import LiveStreamTesting
import Synchronization
import Testing
@testable import LiveMediaCore
import LiveMediaParts

private func shape(_ width: Int = 1_080, _ height: Int = 1_920, fps: Int = 30, kbps: Int = 6_000, shown: Bool = true) -> ScreenShape {
    ScreenShape(width: width, height: height, fps: fps, bitrateKbps: kbps, codec: .h264, isShown: shown)
}

private func folder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("screen-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private final class FakePublisher: StreamPublisher {
    let source = StateSource(PublishState.idle)
    let statsSource = StateSource(PublishStats(network: NetworkInput(atMs: 0, connected: false, queuedMs: 0, queuedBytes: 0, sentKbps: 0)))
    let keyFrameRequests: AsyncStream<Void>
    let ask: AsyncStream<Void>.Continuation
    let targets = Collected<PublishTarget>()
    let formats = Collected<VideoFormat>()
    let frames = Collected<EncodedFrame>()
    let stops = Collected<Int>()

    var state: StateValue<PublishState> { source.state }
    var stats: StateValue<PublishStats> { statsSource.state }

    init() { (keyFrameRequests, ask) = AsyncStream.makeStream() }

    func start(_ target: PublishTarget, policy: ReconnectPolicy) throws {
        targets.append(target)
        source.send(.live(sinceMs: 0, reconnects: 0))
    }

    func onNetworkChanged() {}
    func stop() async { stops.append(1) }
    func close() {}
    func setDelay(ms: Int64) {}
    func drainDelay() async {}
    func onVideoFormat(_ format: VideoFormat) { formats.append(format) }
    func onAudioFormat(_ format: AudioFormat) {}
    func onFrame(_ frame: EncodedFrame) { frames.append(frame) }

    var video: [EncodedFrame] { frames.all.filter { $0.kind == .video } }
    var audio: [EncodedFrame] { frames.all.filter { $0.kind == .audio } }
}

private final class FakeFitter: ScreenFitter {
    let asked = Collected<[Int]>()

    func fit(_ image: any MediaImage, rotationDeg: Int, width: Int, height: Int) -> (any MediaImage)? {
        asked.append([rotationDeg, width, height])
        return FakeImage(width, height)
    }
}

private struct Rig {
    let world = World()
    let encoders = FakeEncoders()
    let publisher = FakePublisher()
    let fitter = FakeFitter()
    let link = Shared<ScreenLink?>(ScreenLink(port: 4_000, key: "key", shape: shape()))
    let ends = Collected<ScreenSender.End>()
    let sender: ScreenSender

    final class Shared<Value: Sendable>: Sendable {
        let value: Mutex<Value>
        init(_ value: Value) { self.value = Mutex(value) }
    }

    init() {
        let (ends, link) = (ends, link)
        sender = ScreenSender(
            parts: .init(encoders: encoders, audioEncoders: FakeAudioEncoders(), fitter: fitter, publisher: publisher, queue: world),
            readLink: { link.value.withLock { $0 } }
        ) { ends.append($0) }
        sender.start()
        world.advance()
    }

    /// 画面が動いている。60fps で届く。
    func play(_ ms: Int64, rotationDeg: Int = 0) {
        for _ in 0..<ms * 60 / 1_000 {
            sender.offer(FakeImage(1_170, 2_532), rotationDeg: rotationDeg, atNs: world.nowNs)
            world.advance(16)
        }
    }

    func set(_ next: ScreenShape?) {
        link.value.withLock { $0 = next.map { ScreenLink(port: 4_000, key: "key", shape: $0) } }
        world.advance(1_300)
    }
}

struct ScreenSenderTests {
    @Test func 画面を配信の大きさとコマ数で_1秒ごとのキーフレームで送る() {
        let rig = Rig()
        #expect(rig.publisher.targets.all.first?.url.absoluteString == "rtmp://127.0.0.1:4000/live")
        rig.play(4_000, rotationDeg: 90)
        #expect(rig.fitter.asked.all.first == [90, 1_080, 1_920])
        let sent = rig.publisher.video
        #expect((105...125).contains(sent.count), "\(sent.count)")
        let keys = sent.filter(\.isKeyFrame).map(\.ptsUs)
        #expect(keys.count >= 3 && zip(keys, keys.dropFirst()).allSatisfy { $1 - $0 <= 1_100_000 })
        #expect(rig.encoders.state.withLock { $0.opened.first?.bitrateKbps } == 6_000)
    }

    @Test func 動かない画面でも同じ絵を送り続け_時刻は戻らない() {
        let rig = Rig()
        rig.play(500)
        let before = rig.publisher.video.count
        rig.world.advance(10_000)
        let still = rig.publisher.video.count - before
        #expect((40...60).contains(still), "\(still)")
        rig.play(500)
        let times = rig.publisher.video.map(\.ptsUs)
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 && $1 - $0 < 450_000 })
        #expect(rig.ends.all.isEmpty)
    }

    @Test func 場面に出ていないあいだは_つながりを保つだけにする() {
        let rig = Rig()
        rig.play(1_000)
        rig.set(shape(shown: false))
        let before = rig.publisher.video.count
        rig.play(10_000)
        #expect((8...13).contains(rig.publisher.video.count - before), "\(rig.publisher.video.count - before)")
        rig.set(shape())
        let back = rig.publisher.video.count
        rig.play(1_000)
        #expect(rig.publisher.video.count - back > 25)
        #expect(rig.encoders.state.withLock { $0.opened.count } == 1)
    }

    @Test func 画質が下がれば_細さは止めずに_大きさは作り直して合わせる() {
        let rig = Rig()
        rig.play(500)
        rig.set(shape(kbps: 2_000))
        #expect(rig.encoders.current?.bitrates == [2_000])
        rig.set(shape(720, 1_280, kbps: 2_000))
        rig.play(500)
        #expect(rig.publisher.formats.all.map(\.width) == [1_080, 720])
        #expect(rig.encoders.state.withLock { $0.live.count == 1 && $0.most == 1 })
    }

    @Test func 頼まれたらすぐキーフレームを出す() async {
        let rig = Rig()
        rig.play(300)
        let before = rig.publisher.video.filter(\.isKeyFrame).count
        rig.publisher.ask.yield()
        for _ in 0..<1_000 where rig.publisher.video.filter(\.isKeyFrame).count == before {
            rig.play(17)
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(rig.publisher.video.filter(\.isKeyFrame).count > before)
    }

    @Test func 配信していなければ始めず_配信が終われば自分で終わる() {
        let early = Collected<ScreenSender.End>()
        let world = World()
        let sender = ScreenSender(
            parts: .init(encoders: FakeEncoders(), audioEncoders: FakeAudioEncoders(), fitter: FakeFitter(), publisher: FakePublisher(), queue: world),
            readLink: { nil }
        ) { early.append($0) }
        sender.start()
        world.advance(5_000)
        #expect(early.all == [.notLive])

        let rig = Rig()
        rig.play(500)
        rig.set(nil)
        #expect(rig.ends.all == [.liveEnded])
        let count = rig.publisher.frames.all.count
        rig.play(1_000)
        #expect(rig.publisher.frames.all.count == count && rig.encoders.state.withLock { $0.live.isEmpty })
    }

    @Test func アプリが落ちて届かなくなったら_10秒であきらめる() {
        let rig = Rig()
        rig.play(500)
        rig.publisher.source.send(.reconnecting(lostAtMs: 0, attempt: 1, nextAttemptAtMs: nil, cause: .network))
        rig.world.advance(8_000)
        #expect(rig.ends.all.isEmpty)
        rig.publisher.source.send(.live(sinceMs: 0, reconnects: 1))
        rig.world.advance(1_500)
        rig.publisher.source.send(.reconnecting(lostAtMs: 0, attempt: 1, nextAttemptAtMs: nil, cause: .network))
        rig.world.advance(13_000)
        #expect(rig.ends.all == [.liveEnded])
    }

    @Test func 符号化器が壊れても作り直し_続けば終わる() {
        let rig = Rig()
        rig.play(500)
        rig.encoders.current?.breakDown()
        rig.world.advance()
        rig.play(1_000)
        #expect(rig.encoders.state.withLock { $0.opened.count } == 2 && rig.ends.all.isEmpty)
        rig.encoders.state.withLock { $0.refuses = { _ in true } }
        rig.encoders.current?.breakDown()
        rig.world.advance()
        rig.play(8_000)
        #expect(rig.ends.all == [.failed])
    }

    @Test func 止めているあいだは新しい絵も音も送らないが_つながりは残す() {
        let rig = Rig()
        rig.play(500)
        rig.sender.setPaused(true)
        rig.world.advance()
        let (asked, video) = (rig.fitter.asked.all.count, rig.publisher.video.count)
        rig.play(2_000)
        #expect(rig.fitter.asked.all.count == asked && rig.publisher.video.count > video)
        rig.sender.setPaused(false)
        rig.play(500)
        #expect(rig.fitter.asked.all.count > asked)
    }

    @Test func 音は届いた分だけを送り_鳴っていないあいだを無音で埋めない() {
        let rig = Rig()
        func sound(_ ms: Int64) {
            for _ in 0..<ms / 20 {
                rig.sender.offer(audio: [Float](repeating: 0.5, count: 882 * 2), channels: 2, sampleRate: 44_100, atNs: rig.world.nowNs)
                rig.world.advance(20)
            }
        }
        sound(1_000)
        rig.world.advance(5_000)
        sound(1_000)
        let times = rig.publisher.audio.map(\.ptsUs)
        #expect((88...95).contains(times.count), "\(times.count)")
        let gaps = zip(times, times.dropFirst()).map { $1 - $0 }
        #expect(gaps.filter { $0 > 100_000 }.count == 1)
        #expect(gaps.allSatisfy { $0 > 20_000 })
    }

    @Test func 端末の音の並びを読む() {
        func layout(_ bits: Int, float: Bool = false, big: Bool = false, planar: Bool = false) -> PcmLayout {
            PcmLayout(sampleRate: 44_100, channels: 2, bits: bits, isFloat: float, isBigEndian: big, isPlanar: planar)
        }
        #expect(layout(16, big: true).samples(Data([0x40, 0, 0xC0, 0])) == [0.5, -0.5])
        #expect(layout(16).samples(Data([0, 0x40, 0, 0xC0, 1])) == [0.5, -0.5])
        #expect(layout(16, planar: true).samples(Data([0, 0x40, 0, 0x20, 0, 0xC0, 0, 0xE0])) == [0.5, -0.5, 0.25, -0.25])
        #expect(layout(32, float: true).samples(Data([0, 0, 0, 0x3F, 0, 0, 0x80, 0xBF])) == [0.5, -1])
        #expect(layout(32, big: true).samples(Data([0x40, 0, 0, 0, 0xC0, 0, 0, 0])) == [0.5, -0.5])
        #expect(layout(24).samples(Data(count: 12)) == nil)
        #expect([1, 3, 6, 8, 0].map(ScreenTurn.degrees) == [0, 180, 90, 270, 0])
    }
}

struct ScreenLinkTests {
    @Test func 紙は読み書きでき_壊れていれば無いものとし_合言葉を字に出さない() throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(ScreenLink.read(from: dir) == nil)
        let link = ScreenLink(port: 5_000, key: "TESTKEY9", shape: shape(fps: 60))
        try link.write(to: dir)
        #expect(ScreenLink.read(from: dir) == link && link.shape == shape(fps: 60))
        var dumped = ""
        dump(link, to: &dumped)
        #expect(!"\(link)\(String(reflecting: link))\(dumped)".contains("TESTKEY9"))
        for bad in ["", "{", "{\"port\":1}"] {
            try Data(bad.utf8).write(to: dir.appendingPathComponent("screen-link.json"))
            #expect(ScreenLink.read(from: dir) == nil)
        }
        var wrong = link
        wrong.width = 99_999
        try wrong.write(to: dir)
        #expect(ScreenLink.read(from: dir) == nil)
        ScreenLink.remove(from: dir)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        #expect(ScreenShare.groupId(bundleId: "a.b") == "group.a.b" && ScreenShare.groupId(bundleId: "a.b.broadcast") == "group.a.b")
    }

    /// 拡張の送信 → この端末の中の回線 → アプリの受信、を本物の RTMP で通す。
    @Test(.timeLimit(.minutes(2))) func 拡張が送った映像と音が_アプリに届き_配信が終われば拡張も終わる() async throws {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try ScreenLink(port: 1, key: "old", shape: shape()).write(to: dir)
        let queue = DispatchWorkQueue("test", qos: .userInitiated)
        let feed = EncodedFeed(decoders: NoDecoders(), queue: queue)
        let receiver = ScreenReceiver(feed: feed, clock: SystemLiveClock(), directory: dir) { PosixByteListener() }
        #expect(ScreenLink.read(from: dir) == nil, "前の回の紙が残っている")
        receiver.set(shape(720, 1_280, kbps: 2_000))
        #expect(await until { ScreenLink.read(from: dir) != nil })

        let got = Collected<(frame: EncodedFrame, width: Int)>()
        feed.relay { if case .frame(let frame, let format, _) = $0 { got.append((frame, format.width)) } }
        let ends = Collected<ScreenSender.End>()
        let encoders = FakeEncoders()
        let sender = ScreenSender(directory: dir, parts: .init(
            encoders: encoders, audioEncoders: FakeAudioEncoders(), fitter: FakeFitter(),
            publisher: RtmpStreamPublisher(clock: SystemLiveClock(), channels: PosixChannel.Factory()), queue: queue
        )) { ends.append($0) }
        sender.start()
        let feeder = Task {
            while !Task.isCancelled {
                sender.offer(FakeImage(1_170, 2_532), rotationDeg: 0, atNs: queue.nowNs)
                sender.offer(audio: [Float](repeating: 0.1, count: 960), channels: 1, sampleRate: 48_000, atNs: queue.nowNs)
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        #expect(await until { got.all.count > 30 })
        #expect(got.all.first?.frame.isKeyFrame == true && got.all.first?.width == 720)
        // 合言葉も番号も変えずに、頼む形だけを変える。
        receiver.set(shape(1_080, 1_920, kbps: 4_000))
        #expect(await until { got.all.last?.width == 1_080 })
        receiver.set(nil)
        #expect(await until { ends.all == [.liveEnded] })
        #expect(ScreenLink.read(from: dir) == nil)
        feeder.cancel()
        await sender.stop()
    }

    private func until(_ met: () -> Bool) async -> Bool {
        for _ in 0..<6_000 {
            if met() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return met()
    }

    private struct NoDecoders: DecoderFactory {
        func openVideo(
            _ format: VideoFormat, onOutput: @escaping @Sendable ((image: any MediaImage, ptsUs: Int64)?) -> Void
        ) throws -> any VideoDecoding { throw EngineFailure.feed }
        func openAudio(_ format: AudioFormat) throws -> any AudioDecoding { throw EngineFailure.feed }
    }
}
