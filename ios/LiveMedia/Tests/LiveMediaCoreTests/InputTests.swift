import Foundation
import LiveCore
import LiveCoreTesting
import LiveStream
import Synchronization
import Testing
@testable import LiveMediaCore

private let ms: Int64 = 1_000_000

/// 条件がそろうまで待つ。実際の時間で動くもの（スレッド）の試験に使う。
/// ほかの重い試験と同じ機械で並んで走るので、上限は長く取る。
private func eventually(_ limitSec: Double = 60, _ met: () -> Bool) async -> Bool {
    let end = Date(timeIntervalSinceNow: limitSec)
    while Date() < end {
        if met() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return met()
}

struct PlayoutTests {
    @Test func 届く間隔が揺れても決めた遅れで等間隔に出す() {
        var clock = PlayoutClock(delayUs: 150_000)
        var random = Seeded(1)
        var shown: [Int64] = []
        for i in 0..<600 {
            let pts = Int64(i) * 33_333
            let arrive = 5_000_000 + pts + Int64.random(in: 0...100_000, using: &random)
            clock.onArrival(ptsUs: pts, nowUs: arrive)
            shown.append(arrive + clock.waitUs(ptsUs: pts, nowUs: arrive))
        }
        let gaps = zip(shown, shown.dropFirst()).dropFirst(60).map { $1 - $0 }
        #expect(gaps.allSatisfy { abs($0 - 33_333) < 6_000 })
    }

    @Test func 送り手が時刻を付け直しても待たせすぎない() {
        var clock = PlayoutClock(delayUs: 150_000)
        clock.onArrival(ptsUs: 100_000_000, nowUs: 5_000_000)
        clock.onArrival(ptsUs: 0, nowUs: 5_100_000)
        #expect(clock.waitUs(ptsUs: 0, nowUs: 5_100_000) == 150_000)
        #expect(clock.waitUs(ptsUs: 900_000_000, nowUs: 5_100_000) == 1_000_000)
        clock.reset()
        #expect(clock.waitUs(ptsUs: 0, nowUs: 0) == 0)
    }

    @Test func 音は溜まってから出し始め_途切れたら溜め直し_溜まりすぎたら戻す() {
        let buffer = JitterBuffer(targetFrames: 100, maxFrames: 400)
        var out = [Float](repeating: 9, count: 100)
        func write(_ frames: Int, _ value: Float) { buffer.write([Float](repeating: value, count: frames * 2), count: frames) }
        write(60, 1)
        buffer.read(into: &out)
        #expect(out.allSatisfy { $0 == 0 })
        write(60, 1)
        buffer.read(into: &out)
        #expect(out.allSatisfy { $0 == 1 })
        buffer.read(into: &out)
        buffer.read(into: &out)
        #expect(out.last == 0)
        write(30, 1)
        buffer.read(into: &out)
        #expect(out.allSatisfy { $0 == 0 }, "溜め直していない")
        write(300, 2)
        write(300, 3)
        // 目標の100まで戻り、新しい方だけが残る。
        buffer.read(into: &out)
        #expect(out.allSatisfy { $0 == 3 })
        buffer.clear()
        buffer.read(into: &out)
        #expect(out.allSatisfy { $0 == 0 })
    }
}

/// 復号したことだけを数える。
private final class FakeDecoders: DecoderFactory {
    struct State {
        var video = 0
        var openVideo = 0
        var audio = 0
        var openAudio = 0
        var broken = false
    }

    let state = Mutex(State())

    private final class Video: VideoDecoding {
        let owner: FakeDecoders
        let onOutput: @Sendable ((image: any MediaImage, ptsUs: Int64)?) -> Void

        init(_ owner: FakeDecoders, _ onOutput: @escaping @Sendable ((image: any MediaImage, ptsUs: Int64)?) -> Void) {
            (self.owner, self.onOutput) = (owner, onOutput)
        }

        func decode(_ frame: EncodedFrame) throws {
            let broken = owner.state.withLock {
                $0.video += 1
                return $0.broken
            }
            onOutput(broken ? nil : (FakeImage(1_280, 720, "\(frame.ptsUs)"), frame.ptsUs))
        }

        func close() { owner.state.withLock { $0.openVideo -= 1 } }
    }

    private final class Audio: AudioDecoding {
        let sampleRate = 48_000
        let channels = 2
        let owner: FakeDecoders

        init(_ owner: FakeDecoders) { self.owner = owner }

        func decode(_ data: Data) throws -> [Float] {
            owner.state.withLock { $0.audio += 1 }
            return [Float](repeating: 0.5, count: 2_048)
        }
    }

    func openVideo(
        _ format: VideoFormat, onOutput: @escaping @Sendable ((image: any MediaImage, ptsUs: Int64)?) -> Void
    ) throws -> any VideoDecoding {
        state.withLock { $0.openVideo += 1 }
        return Video(self, onOutput)
    }

    func openAudio(_ format: AudioFormat) throws -> any AudioDecoding {
        state.withLock { $0.openAudio += 1 }
        return Audio(self)
    }
}

struct EncodedFeedTests {
    private let world = World()
    private let decoders = FakeDecoders()

    private func send(_ feed: EncodedFeed, _ count: Int, from: Int = 0) {
        for i in from..<from + count {
            feed.onFrame(videoFrame(Int64(i) * 33, key: i % 30 == 0))
            feed.onFrame(audioFrame(Int64(i) * 33))
            world.advance(33)
        }
    }

    @Test func 場面に出しているあいだだけ復号し_キーフレームから決めた遅れで出す() {
        let feed = EncodedFeed(decoders: decoders, queue: world)
        feed.onVideoFormat(videoFormat(1_280, 720))
        feed.onAudioFormat(audioFormat())
        send(feed, 45)
        #expect(decoders.state.withLock { $0.video == 0 && $0.audio == 0 && $0.openVideo == 0 })

        let shown = Collected<Int64>()
        feed.open { event in
            if case .frame(let image, _) = event { shown.append(Int64((image as! FakeImage).label)! / 1_000) }
        }
        send(feed, 45, from: 45)
        world.advance(300)
        #expect(shown.all.first == 1_980, "キーフレームの前を出している")
        #expect(shown.all.count == 30)
        feed.close()
        world.advance()
        let decoded = decoders.state.withLock { $0.video }
        send(feed, 30, from: 90)
        #expect(decoders.state.withLock { $0.video == decoded && $0.openVideo == 0 })
    }

    @Test func 切れたら2秒以内に知らせ_また届けば戻る() {
        let feed = EncodedFeed(decoders: decoders, queue: world)
        let lost = Collected<Bool>()
        feed.open { if case .lost(let now) = $0 { lost.append(now) } }
        feed.onVideoFormat(videoFormat(1_280, 720))
        send(feed, 30)
        #expect(lost.all.isEmpty)
        world.advance(2_500)
        #expect(lost.all == [true])
        send(feed, 30, from: 30)
        world.advance(200)
        #expect(lost.all == [true, false])
        feed.onEnded()
        world.advance()
        #expect(lost.all == [true, false, true])
        #expect(decoders.state.withLock { $0.openVideo } == 0)
    }

    @Test func 復号せずに渡すときも_キーフレームから_決めた遅れの等間隔で渡す() {
        let feed = EncodedFeed(decoders: decoders, queue: world)
        feed.onVideoFormat(videoFormat(1_280, 720))
        send(feed, 10)
        let passed = Collected<(pts: Int64, at: Int64)>()
        let lost = Collected<Int>()
        feed.relay { event in
            switch event {
            case .frame(let frame, let format, let atNs):
                #expect(format.width == 1_280)
                passed.append((frame.ptsUs, atNs))
            case .lost: lost.append(1)
            }
        }
        send(feed, 60, from: 10)
        #expect(passed.all.first?.pts == 990_000)
        #expect(passed.all.count >= 34)
        #expect(zip(passed.all, passed.all.dropFirst()).allSatisfy { $1.at - $0.at == 33 * ms })
        #expect(decoders.state.withLock { $0.video == 0 && $0.openVideo == 0 })
        world.advance(3_000)
        #expect(lost.all == [1])
        send(feed, 40, from: 70)
        feed.onEnded()
        world.advance()
        #expect(lost.all == [1, 1])
        feed.close()
    }

    @Test func 復号器が壊れたら1秒おきにキーフレームからやり直す() {
        decoders.state.withLock { $0.broken = true }
        let feed = EncodedFeed(decoders: decoders, queue: world)
        let shown = Collected<Int>()
        feed.open { if case .frame = $0 { shown.append(1) } }
        feed.onVideoFormat(videoFormat(1_280, 720))
        send(feed, 90)
        #expect((1...4).contains(decoders.state.withLock { $0.video }))
        decoders.state.withLock { $0.broken = false }
        send(feed, 90, from: 90)
        #expect(shown.all.count > 25)
    }

    @Test func 音は混ぜられているあいだだけ復号する() {
        let feed = EncodedFeed(decoders: decoders, queue: world)
        feed.onAudioFormat(audioFormat())
        var out = [Float](repeating: 0, count: 2_048)
        for i in 0..<30 {
            feed.sound.read(into: &out)
            send(feed, 1, from: i)
        }
        #expect(out.contains { $0 > 0.4 })
        send(feed, 60, from: 30)
        let count = decoders.state.withLock { $0.audio }
        #expect(count < 70)
        send(feed, 30, from: 90)
        #expect(decoders.state.withLock { $0.audio } == count)
    }
}

struct PlaylistTests {
    private func player(_ media: FakeMedia, _ ids: [String], stillMs: Int64 = 30, loop: Bool = false, paused: Bool = false) -> PlaylistPlayer {
        PlaylistPlayer(assets: NoAssets(), media: media, assetIds: ids, stillMs: stillMs, loop: loop, volume: 1, paused: paused)
    }

    @Test func 順に流し_読めないものは飛ばして_終われば何も出さない() async {
        let media = FakeMedia()
        let playing = player(media, ["a.mp4", "bad.mp4", "missing", "torn.mp4", "b.png", "c.m4a"])
        #expect(await eventually { playing.isClosed })
        #expect(media.played.all == ["a.mp4@0", "torn.mp4@0", "c.m4a@0"])
        if case .nothing = playing.now {} else { Issue.record("終わったのに絵が残っている") }
    }

    @Test func 全部読めなければ空回りせずにやめる() async {
        let media = FakeMedia()
        let playing = player(media, ["torn.mp4", "bad.png"], loop: true)
        #expect(await eventually { playing.isClosed })
        #expect(media.played.all.count == 1)
    }

    @Test func 止めたら復号を手放し_戻したら続きから流す() async throws {
        let media = FakeMedia()
        let playing = player(media, ["long.mp4"], paused: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(media.played.all.isEmpty)
        playing.update(loop: false, volume: 1, paused: false)
        #expect(await eventually { if case .video = playing.now { true } else { false } })
        playing.update(loop: false, volume: 1, paused: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!playing.isClosed && media.played.all == ["long.mp4@0"])
        if case .video = playing.now {} else { Issue.record("止めたら最後の1枚を残すはず") }
        playing.update(loop: false, volume: 1, paused: false)
        #expect(await eventually { media.played.all.count == 2 })
        #expect(media.played.all.last != "long.mp4@0", "頭から流し直している")
        playing.close()
        #expect(await eventually { playing.isClosed })
    }

    @Test func OSに復号を止められても_次へ飛ばさず続きから流す() async {
        let media = FakeMedia()
        let playing = player(media, ["taken.mp4", "a.mp4"])
        #expect(await eventually { playing.isClosed })
        #expect(media.played.all == ["taken.mp4@0", "taken.mp4@40", "a.mp4@0"])
        let songs = FakeMedia()
        let bgm = BgmPlayer(["taken.m4a", "a.m4a"].map { URL(fileURLWithPath: "/\($0)") }, loop: false, media: songs) {}
        #expect(await eventually { songs.played.all == ["taken.m4a@0", "taken.m4a@40", "a.m4a@0"] })
        bgm.close()
    }

    @Test func 音量は急に上げず_閉じたら待たずに終わる() async {
        let media = FakeMedia()
        let playing = player(media, ["c.m4a"], loop: true)
        #expect(await eventually { media.played.all.count >= 2 })
        var out = [Float](repeating: 0, count: 2_048)
        playing.read(into: &out)
        #expect(out[0] < 0.01 && out[2_000] > out[0])
        playing.close()
        #expect(await eventually { playing.isClosed })
    }

    @Test func 同じ中身なら音量だけ変え_中身が変われば作り直し_隠せば止める() async {
        let media = FakeMedia()
        let audio = Mutex<[Bool]>([])
        let stage = PlaylistStage(assets: NoAssets(), media: media) { source in audio.withLock { $0.append(source != nil) } }
        func scene(_ ids: [String], volume: Float = 1, visible: Bool = true) -> Scene {
            Scene(id: "s", name: "s", layers: [.playlist(.init(id: "p", frame: .full, visible: visible, assetIds: ids, volume: volume))])
        }
        stage.sync(scene(["b.png"]), paused: false)
        stage.sync(scene(["b.png"], volume: 0.5), paused: true)
        #expect(audio.withLock { $0 } == [true])
        #expect(await eventually { if case .still("b.png") = stage.shown { true } else { false } })
        stage.sync(scene(["c.m4a"]), paused: false)
        #expect(audio.withLock { $0 } == [true, false, true])
        stage.sync(scene(["c.m4a"], visible: false), paused: false)
        #expect(audio.withLock { $0 } == [true, false, true, false])
        if case .nothing = stage.shown {} else { Issue.record("隠したのに残っている") }
    }

    @Test func BGMは順に流し_1周して読めなければ知らせる() async {
        let media = FakeMedia()
        let failed = Mutex(0)
        let urls = ["torn1.m4a", "ok.m4a", "torn2.m4a"].map { URL(fileURLWithPath: "/\($0)") }
        let bgm = BgmPlayer(urls, loop: true, media: media) { failed.withLock { $0 += 1 } }
        #expect(await eventually { media.played.all.count >= 5 })
        bgm.close()
        #expect(failed.withLock { $0 } == 0)
        let none = BgmPlayer([urls[0], urls[2]], loop: true, media: media) { failed.withLock { $0 += 1 } }
        #expect(await eventually { failed.withLock { $0 } == 1 })
        none.close()
    }
}

final class FakeMic: MicSource {
    struct State {
        var onSamples: (@Sendable ([Float], Int64) -> Void)?
        var onLost: (@Sendable () -> Void)?
        var opened: [String?] = []
        var closed = 0
        var refuses = false
        var permission = true
    }

    let state = Mutex(State())
    private let clock = ContinuousClock.now

    var hasPermission: Bool { state.withLock { $0.permission } }
    func watch(_ onInputs: @escaping @Sendable ([AudioInput]) -> Void) { onInputs([AudioInput(id: "in", name: "本体", isBuiltIn: true)]) }

    func open(
        inputId: String?, onSamples: @escaping @Sendable ([Float], _ atNs: Int64) -> Void, onLost: @escaping @Sendable () -> Void
    ) throws {
        try state.withLock { state in
            state.opened.append(inputId)
            if state.refuses { throw EngineFailure.microphone }
            state.onSamples = onSamples
            state.onLost = onLost
        }
    }

    func close() {
        state.withLock {
            $0.closed += 1
            $0.onSamples = nil
            $0.onLost = nil
        }
    }

    func send(_ frames: Int, _ atNs: Int64, value: Float = 0.3) { state.withLock { $0.onSamples }?([Float](repeating: value, count: frames), atNs) }
}

final class FakeAudioEncoders: AudioEncoderFactory {
    struct State {
        var refuses = false
        var opened = 0
        var pcm: [(ptsUs: Int64, peak: Int16)] = []
    }

    let state = Mutex(State())

    private final class Encoder: AudioEncoding {
        let owner: FakeAudioEncoders
        let onOutput: (EncoderOutput.Audio) -> Void

        init(_ owner: FakeAudioEncoders, _ onOutput: @escaping (EncoderOutput.Audio) -> Void) {
            (self.owner, self.onOutput) = (owner, onOutput)
            onOutput(.format(audioFormat()))
        }

        func encode(_ pcm: [Int16], ptsUs: Int64) throws {
            try owner.state.withLock {
                if $0.refuses { throw EngineFailure.encoder }
                $0.pcm.append((ptsUs, pcm.map { abs(Int32($0)) }.max().map { Int16(clamping: $0) } ?? 0))
            }
            onOutput(.frame(try EncodedFrame(kind: .audio, data: Data([1, 2, 3]), ptsUs: ptsUs, isKeyFrame: true)))
        }
    }

    func open(bitrateKbps: Int, onOutput: @escaping (EncoderOutput.Audio) -> Void) throws -> any AudioEncoding {
        try state.withLock {
            if $0.refuses { throw EngineFailure.encoder }
            $0.opened += 1
        }
        return Encoder(self, onOutput)
    }
}

struct SoundEngineTests {
    private final class Rig: Sendable {
        let mic = FakeMic()
        let encoders = FakeAudioEncoders()
        let media = FakeMedia()
        let problems = Mutex<[String: EngineFailure]>([:])
        let frames = Collected<EncodedFrame>()
        let origin = ContinuousClock.now

        @Sendable func now() -> Int64 {
            let c = (ContinuousClock.now - origin).components
            return 1_000_000_000 + c.seconds * 1_000_000_000 + c.attoseconds / 1_000_000_000
        }

        func engine() -> SoundEngine {
            SoundEngine(
                .init(mic: mic, encoders: encoders, media: media, nowNs: { self.now() }),
                .init(
                    onFormat: { _ in }, onFrame: { self.frames.append($0) }, onProblem: { place, failure in self.problems.withLock { $0[place] = failure } },
                    onBgmFailed: { _ in }
                )
            )
        }
    }

    @Test func マイクが無くても無音を実際の速さで流し_戻れば声になる() async throws {
        let rig = Rig()
        rig.mic.state.withLock { $0.refuses = true }
        let engine = rig.engine()
        engine.update { $0.session = .init(startNs: rig.now(), bitrateKbps: 128) }
        #expect(await eventually { rig.encoders.state.withLock { $0.pcm.count > 25 } })
        #expect(rig.problems.withLock { $0[SoundEngine.micPlace] } == .microphone)
        let silent = rig.encoders.state.withLock { $0.pcm }
        #expect(silent.allSatisfy { $0.peak == 0 })
        // 実際の時間より先に進まず、抜けも無い。
        #expect((silent.last?.ptsUs ?? .max) <= (rig.now() - 1_000_000_000) / 1_000)
        #expect(zip(silent, silent.dropFirst()).allSatisfy { (20_000...22_500).contains($1.ptsUs - $0.ptsUs) })

        rig.mic.state.withLock { $0.refuses = false }
        #expect(await eventually { rig.mic.state.withLock { $0.onSamples != nil } })
        for _ in 0..<20 {
            rig.mic.send(1_024, rig.now() - 21_333_333)
            try await Task.sleep(for: .milliseconds(21))
        }
        #expect(await eventually { rig.encoders.state.withLock { ($0.pcm.last?.peak ?? 0) > 5_000 } })
        #expect(rig.problems.withLock { $0.isEmpty })
        let pts = rig.encoders.state.withLock { $0.pcm.map(\.ptsUs) }
        #expect(zip(pts, pts.dropFirst()).allSatisfy { $0 < $1 })

        // 通話に取られた。すぐ無音に切り替わる。
        rig.mic.state.withLock { $0.refuses = true }
        let count = pts.count
        rig.mic.state.withLock { $0.onLost }?()
        #expect(await eventually { rig.problems.withLock { $0[SoundEngine.micPlace] } == .microphone })
        #expect(await eventually { rig.encoders.state.withLock { $0.pcm.count } > count + 5 })
        await engine.close()
        #expect(rig.frames.all.count > 40)
    }

    @Test func 消音中は字幕にも声を渡さず_選んだマイクで開き直す() async throws {
        let rig = Rig()
        let tapped = Collected<Int>()
        let engine = rig.engine()
        engine.update {
            $0.tap = { tapped.append($0.count) }
            $0.controls.micMuted = true
        }
        #expect(await eventually { rig.mic.state.withLock { $0.onSamples != nil } })
        for _ in 0..<5 {
            rig.mic.send(1_024, rig.now())
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(tapped.all.isEmpty)
        engine.update { $0.controls = AudioControls(inputId: "usb") }
        rig.mic.send(1_024, rig.now())
        #expect(await eventually { rig.mic.state.withLock { $0.opened.last == "usb" } })
        rig.mic.send(2_048, rig.now())
        #expect(await eventually { tapped.all.contains(1_024) })
        await engine.close()
        #expect(rig.mic.state.withLock { $0.onSamples == nil })
    }

    @Test func 符号化が壊れても1秒後にやり直し_通知の音は配信のあいだだけ鳴る() async throws {
        let rig = Rig()
        rig.mic.state.withLock { $0.refuses = true }
        rig.encoders.state.withLock { $0.refuses = true }
        let engine = rig.engine()
        engine.update { $0.session = .init(startNs: rig.now(), bitrateKbps: 128) }
        #expect(await eventually { rig.problems.withLock { $0[SoundEngine.encoderPlace] } == .encoder })
        rig.encoders.state.withLock { $0.refuses = false }
        #expect(await eventually { rig.problems.withLock { $0[SoundEngine.encoderPlace] } == nil })
        engine.playAlert(URL(fileURLWithPath: "/bell.m4a"), volume: 1)
        #expect(await eventually { rig.encoders.state.withLock { $0.pcm.contains { $0.peak > 5_000 } } })
        await engine.close()
    }
}

private final class FakeSpeech: SpeechRecognition {
    struct State {
        var available = true
        var starts = 0
        var fails = false
        var onText: (@Sendable (String) -> Void)?
        var onEnd: (@Sendable () -> Void)?
    }

    let state = Mutex(State())
    var isAvailable: Bool { state.withLock { $0.available } }

    private final class Session: SpeechSession {
        func append(_ samples: [Float]) {}
        func cancel() {}
    }

    func start(onText: @escaping @Sendable (String) -> Void, onEnd: @escaping @Sendable () -> Void) throws -> any SpeechSession {
        try state.withLock {
            $0.starts += 1
            if $0.fails { throw EngineFailure.microphone }
            $0.onText = onText
            $0.onEnd = onEnd
        }
        return Session()
    }
}

struct CaptionsTests {
    private let scene = Scene(id: "s", name: "s", layers: [.captions(.init(id: "c", frame: Frame(x: 0.04, y: 0.7, width: 0.92, height: 0.1)))])

    private func rig(_ speech: FakeSpeech) -> (Captions, StateSource<CaptionState>, Collected<String?>, Collected<Bool>) {
        let source = StateSource(CaptionState.off)
        let (shown, taps) = (Collected<String?>(), Collected<Bool>())
        let captions = Captions(
            speech: speech, clock: SystemLiveClock(), source: source, setTap: { taps.append($0 != nil) }, show: { shown.append($0) }
        )
        return (captions, source, shown, taps)
    }

    @Test func 話した言葉を出し_認識が終わっても続け_止めれば消す() async {
        let speech = FakeSpeech()
        let (captions, source, shown, taps) = rig(speech)
        captions.set(on: true, scene: scene, allowed: true)
        #expect(await eventually { speech.state.withLock { $0.onText != nil } })
        // 字幕は数秒で消えるので、混んだ機械で出し損ねても、話し続ければ出る。
        #expect(await eventually {
            speech.state.withLock { $0.onText }?("こんにちは")
            return shown.all.contains("こんにちは")
        })
        speech.state.withLock { $0.onEnd }?()
        #expect(await eventually { speech.state.withLock { $0.starts } == 2 })
        // 場面が同じなら、やり直さない。
        captions.set(on: true, scene: scene, allowed: true)
        // 熱で止まっているあいだも、使えないとは言わない。
        captions.set(on: true, scene: scene, allowed: false)
        speech.state.withLock { $0.onEnd }?()
        #expect(await eventually { shown.all.last == .some(nil) && taps.all.last == false })
        #expect(source.value == .on)
        captions.set(on: false, scene: scene, allowed: true)
        #expect(await eventually { source.value == .off })
    }

    @Test func 場面に字幕が無ければ認識せず_使えない端末では知らせる() async throws {
        let speech = FakeSpeech()
        let (captions, source, _, _) = rig(speech)
        captions.set(on: true, scene: Scene(id: "s", name: "s"), allowed: true)
        #expect(await eventually { source.value == .on })
        #expect(speech.state.withLock { $0.starts } == 0)
        speech.state.withLock { $0.available = false }
        captions.set(on: true, scene: scene, allowed: true)
        #expect(await eventually { source.value == .unavailable })
        _ = captions
    }

    @Test func 何度も始まらなければあきらめ_入れ直せばまた試す() async throws {
        let speech = FakeSpeech()
        speech.state.withLock { $0.fails = true }
        let source = StateSource(CaptionState.off)
        let captions = Captions(speech: speech, clock: Fast(), source: source, setTap: { _ in }, show: { _ in })
        captions.set(on: true, scene: scene, allowed: true)
        #expect(await eventually { source.value == .unavailable })
        #expect(speech.state.withLock { $0.starts } == 5)
        speech.state.withLock { $0.fails = false }
        captions.set(on: false, scene: scene, allowed: true)
        captions.set(on: true, scene: scene, allowed: true)
        #expect(await eventually { source.value == .on && speech.state.withLock { $0.starts } == 6 })
    }

    /// 100倍速く進む時計。
    private struct Fast: LiveClock {
        private let real = SystemLiveClock()
        func monotonicMs() -> Int64 { real.monotonicMs() * 100 }
        func epochMs() -> Int64 { real.epochMs() }
        func sleep(ms: Int64) async throws { try await real.sleep(ms: max(1, ms / 100)) }
    }

    @Test func 字幕は2行に収め_出した行を動かさず_黙れば消す() {
        let text = CaptionText(perLine: 6)
        #expect(text.at(0) == nil)
        text.accept(" あいうえおかきく ", nowMs: 1_000)
        #expect(text.at(1_100) == "あいうえおか\nきく")
        text.accept("あいうえおかきくけこさしすせ", nowMs: 2_000)
        #expect(text.at(2_100) == "きくけこさし\nすせ")
        #expect(text.at(6_000) != nil && text.at(6_001) == nil)
        #expect(Captions.perLine(scene) == 17)
        #expect(Captions.perLine(Scene(id: "s", name: "s")) == nil)
    }
}
