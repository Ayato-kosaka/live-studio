#if os(macOS) || os(Linux)
import Foundation
import LiveCore
import LiveStreamTesting
import Synchronization
import Testing
@testable import LiveStream

/// 外部カメラの受け口を、本物の送り手（ffmpeg）と、乱暴な相手で試す。
@Suite(.serialized, .enabled(if: Ffmpeg.isInstalled), .timeLimit(.minutes(2)))
struct ReceiverTests {
    private final class Heard: RtmpReceiverListener {
        struct Notes {
            var events: [String] = []
            var video: [VideoFormat] = []
            var audio: [AudioFormat] = []
            var frames: [EncodedFrame] = []
        }

        private let storage = Mutex(Notes())
        var notes: Notes { storage.withLock { $0 } }

        func onConnected() { storage.withLock { $0.events.append("connected") } }
        func onDisconnected(_ problem: ReceiveProblem?) { storage.withLock { $0.events.append("disconnected \(problem?.rawValue ?? "-")") } }
        func onVideoFormat(_ format: VideoFormat) { storage.withLock { $0.video.append(format) } }
        func onAudioFormat(_ format: AudioFormat) { storage.withLock { $0.audio.append(format) } }
        func onFrame(_ frame: EncodedFrame) { storage.withLock { $0.frames.append(frame) } }

        func of(_ kind: EncodedFrame.Kind) -> [EncodedFrame] { notes.frames.filter { $0.kind == kind } }
    }

    private final class Rig {
        let heard = Heard()
        let receiver: RtmpReceiver
        var port = 0

        init(_ source: ReceiveSource = .externalCamera) async throws {
            receiver = RtmpReceiver(key: Secret("ab12cd34"), clock: SystemLiveClock(), server: PosixByteListener(), listener: heard, source: source)
            port = try await receiver.start(ports: [0])
        }

        deinit { receiver.close() }

        func send(_ file: URL, key: String = "ab12cd34", codec: [String] = ["-c", "copy"]) throws -> Sender {
            try Sender(file, to: "rtmp://127.0.0.1:\(port)/live/\(key)", codec: codec)
        }

        func wait(_ what: String, _ condition: @escaping (Heard.Notes) -> Bool) async throws {
            for _ in 0..<750 {
                if condition(heard.notes) { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            Issue.record("\(what): \(heard.notes.events)")
        }
    }

    private static let small = Result { try Clip.make(width: 320, height: 240, seconds: 5, kbps: 300) }

    private func pictures(_ frame: EncodedFrame) -> Data {
        guard frame.kind == .video else { return frame.data }
        var kept = Data()
        frame.data.withUnsafeBytes { data in Nal.forEachPicture(data, codec: .h264) { kept.append(contentsOf: data[$0]) } }
        return kept
    }

    @Test func 送った映像と音が_1バイトも変わらずに届く() async throws {
        let clip = try Clip.make(width: 1_280, height: 720, seconds: 3, kbps: 3_000)
        let rig = try await Rig()
        #expect(try rig.send(clip.file).awaitEnd())
        try await rig.wait("終わりが届かない") { $0.events.count == 2 }
        let notes = rig.heard.notes
        #expect(notes.events == ["connected", "disconnected -"])
        #expect(notes.video.map { [$0.width, $0.height] } == [[1_280, 720]])
        #expect(notes.video.first?.sps == clip.video.sps)
        #expect(notes.video.first?.pps == clip.video.pps)
        #expect(notes.audio.map(\.asc) == [clip.audio.asc])
        // 比べる素材は最初の映像から始まる。それより前の音も、受ける側には届いている。
        let received = Array(notes.frames.drop { $0.kind == .audio })
        for kind in [EncodedFrame.Kind.video, .audio] {
            let (sent, got) = (clip.frames.filter { $0.kind == kind }, received.filter { $0.kind == kind })
            #expect(sent.count == got.count)
            #expect(sent.map(pictures) == got.map(pictures))
            #expect(sent.map(\.isKeyFrame) == got.map(\.isKeyFrame))
            #expect(sent.map { $0.ptsUs - sent[0].ptsUs } == got.map { $0.ptsUs - got[0].ptsUs })
        }
        // 映像と音の時刻のずれも、送った側と同じ。
        func gap(_ frames: [EncodedFrame]) -> Int64? {
            guard let audio = frames.first(where: { $0.kind == .audio }), let video = frames.first(where: { $0.kind == .video }) else { return nil }
            return audio.ptsUs - video.ptsUs
        }
        #expect(gap(clip.frames) == gap(received))

        // 本物の復号器に通す。参照の切れた絵があれば苦情が出る。
        let start = Data([0, 0, 0, 1])
        let file = Ffmpeg.temporary("h264")
        defer { try? FileManager.default.removeItem(at: file) }
        let format = try #require(notes.video.first)
        try (start + format.sps + start + format.pps + rig.heard.of(.video).reduce(into: Data()) { $0 += $1.data }).write(to: file)
        #expect(try Ffmpeg.decodeErrors(file) == "")
    }

    @Test(arguments: [(VideoCodec.hevc, 640, 360), (.h264, 2_560, 1_440)])
    func 自分の拡張が送る映像は_HEVCでも1440pでも受ける(_ codec: VideoCodec, _ width: Int, _ height: Int) async throws {
        let clip = try Clip.make(codec: codec, width: width, height: height, seconds: 2, kbps: 1_000)
        let rig = try await Rig(.ownScreen)
        let publisher = RtmpStreamPublisher(clock: SystemLiveClock(), channels: PosixChannel.Factory())
        defer { publisher.close() }
        publisher.onVideoFormat(clip.video)
        publisher.onAudioFormat(clip.audio)
        try publisher.start(PublishTarget(url: "rtmp://127.0.0.1:\(rig.port)/live", streamKey: Secret("ab12cd34")))
        for _ in 0..<750 where !publisher.state.value.isLive { try await Task.sleep(for: .milliseconds(20)) }
        clip.frames.forEach(publisher.onFrame)
        let sent = clip.frames.filter { $0.kind == .video }
        try await rig.wait("届かない") { $0.frames.filter { $0.kind == .video }.count == sent.count }
        let got = rig.heard.of(.video)
        let format = try #require(rig.heard.notes.video.first)
        #expect(format == clip.video)
        func pictures(_ frame: EncodedFrame) -> Data {
            var kept = Data()
            frame.data.withUnsafeBytes { data in Nal.forEachPicture(data, codec: codec) { kept.append(contentsOf: data[$0]) } }
            return kept
        }
        #expect(sent.map(pictures) == got.map(pictures))
        #expect(sent.map(\.isKeyFrame) == got.map(\.isKeyFrame))
    }

    @Test func 順番を入れ替えて符号化した映像も_表示の時刻と復号の時刻の両方で届く() async throws {
        let file = Ffmpeg.temporary("flv")
        defer { try? FileManager.default.removeItem(at: file) }
        try Ffmpeg.run(
            "ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30", "-t", "2",
            "-c:v", "libx264", "-bf", "2", "-g", "30", "-pix_fmt", "yuv420p", file.path
        )
        let rig = try await Rig()
        #expect(try rig.send(file).awaitEnd())
        try await rig.wait("終わりが届かない") { $0.events.count == 2 }
        let video = rig.heard.of(.video)
        let shown = video.map { $0.ptsUs / 1_000 }
        #expect(shown.count == 60)
        #expect(shown.sorted() != shown)
        #expect(zip(shown.sorted(), shown.sorted().dropFirst()).allSatisfy { (32...35).contains($1 - $0) })
        #expect(video.map(\.dtsUs) == video.map(\.dtsUs).sorted())
        #expect(video.allSatisfy { $0.dtsUs <= $0.ptsUs })
    }

    @Test func 合言葉の違う機器はつながらず_何度も間違えると話を聞かない() async throws {
        let clip = try Self.small.get()
        let rig = try await Rig()
        for i in 0..<RtmpReceiver.maxWrongKeys { #expect(try !rig.send(clip.file, key: "wrong\(i)").awaitEnd()) }
        // 正しい合言葉でも、しばらくは手順にも入れない。
        #expect(try !rig.send(clip.file).awaitEnd())
        #expect(rig.heard.notes.events.isEmpty)
        #expect(rig.heard.notes.frames.isEmpty)
    }

    @Test func 切れても_つなぎ直せばまた届く() async throws {
        let clip = try Self.small.get()
        let rig = try await Rig()
        let first = try rig.send(clip.file)
        try await rig.wait("届かない") { $0.frames.count > 30 }
        first.kill()
        try await rig.wait("切れたと分からない") { $0.events.count == 2 }
        let before = rig.heard.notes.frames.count
        let second = try rig.send(clip.file)
        try await rig.wait("戻らない") { $0.frames.count > before + 10 }
        second.kill()
        let notes = rig.heard.notes
        #expect(Array(notes.events.prefix(3)) == ["connected", "disconnected -", "connected"])
        #expect(notes.frames[before...].first { $0.kind == .video }?.isKeyFrame == true)
    }

    @Test func 黙って消えた相手は_5秒で切れたとみなす() async throws {
        let clip = try Self.small.get()
        let rig = try await Rig()
        let relay = Relay(to: rig.port)
        defer { relay.close() }
        let sender = try Sender(clip.file, to: "rtmp://127.0.0.1:\(relay.port)/live/ab12cd34")
        try await rig.wait("届かない") { $0.frames.count > 30 }
        relay.bytesPerSecond = 0
        let start = ContinuousClock.now
        try await rig.wait("切れたと分からない") { $0.events.count == 2 }
        #expect((.milliseconds(4_500) ... .milliseconds(7_000)).contains(ContinuousClock.now - start))
        sender.kill()
    }

    @Test func 古い接続が残っていても_新しくつないだ方に入れ替える() async throws {
        let clip = try Self.small.get()
        let rig = try await Rig()
        let first = try rig.send(clip.file)
        try await rig.wait("届かない") { $0.frames.count > 30 }
        let second = try rig.send(clip.file)
        try await rig.wait("入れ替わらない") { $0.video.count == 2 }
        #expect(rig.heard.notes.events == ["connected", "disconnected -", "connected"])
        _ = (first, second)
    }

    @Test func 受け取れない映像は_理由を付けて断る() async throws {
        let large = try Clip.make(width: 2_560, height: 1_440, seconds: 1, kbps: 3_000)
        let rig = try await Rig()
        let first = try rig.send(large.file)
        try await rig.wait("断らない") { $0.events.count == 2 }
        let second = try rig.send(large.file, codec: ["-an", "-vf", "scale=320:240", "-c:v", "flv1"])
        try await rig.wait("断らない") { $0.events.count == 4 }
        #expect(rig.heard.notes.events == ["connected", "disconnected TOO_LARGE", "connected", "disconnected CODEC"])
        #expect(rig.heard.of(.video).isEmpty)
        _ = (first, second)
    }

    @Test func でたらめなものが届いても_居座られても_待ち受けは続く() async throws {
        let clip = try Self.small.get()
        let rig = try await Rig()
        var random = Seeded(7)
        for _ in 0..<20 {
            let socket = try #require(PosixSocket.connect(port: rig.port))
            _ = socket.write(Data([3] + [UInt8](repeating: 0, count: 1_536 * 2 + 1) + random.bytes(5_000)))
            socket.finishWriting()
            var answered = 0
            while let data = socket.read(), !data.isEmpty { answered += data.count }
            #expect(answered < 10_000)
        }
        // 何も言わない4台が席を埋めても、5秒で空く。
        let silent = (0..<RtmpReceiver.maxConnections).compactMap { _ in PosixSocket.connect(port: rig.port) }
        try await Task.sleep(for: .milliseconds(6_500))
        let sender = try rig.send(clip.file)
        try await rig.wait("受けられない") { $0.frames.count > 10 }
        _ = (silent, sender)
    }

    @Test func 閉じたら_送り手も切れて_それ以上は届かない() async throws {
        let clip = try Self.small.get()
        let rig = try await Rig()
        let sender = try rig.send(clip.file)
        try await rig.wait("届かない") { $0.frames.count > 30 }
        rig.receiver.close()
        _ = try sender.awaitEnd(timeoutMs: 10_000)
        #expect(rig.heard.notes.events.last == "disconnected -")
        let count = rig.heard.notes.frames.count
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.heard.notes.frames.count == count)
        #expect(PosixSocket.connect(port: rig.port) == nil)
    }

    @Test func 壊れた映像の中身でも_決まった断り方しかしない() throws {
        let flv = [UInt8](try Data(contentsOf: Self.small.get().file))
        var random = Seeded(11)
        for _ in 0..<20_000 {
            var media = IncomingMedia()
            let from = Int.random(in: 13..<2_000, using: &random)
            var data = Array(flv[from..<from + Int.random(in: 0..<120, using: &random)])
            if data.count > 2 {
                data[0] = 0x17
                data[1] = UInt8.random(in: 0...1, using: &random)
            }
            do { _ = try media.video(data, timestampMs: 0) } catch { #expect(error is UnsupportedMedia) }
            if !data.isEmpty { data[0] = 0xAF }
            _ = media.audio(data, timestampMs: 0)
        }
        // 自分の拡張からの形でも同じ。
        for _ in 0..<20_000 {
            var media = IncomingMedia(.ownScreen)
            media.metadata(.object(["width": .number(640), "height": .number(360)]))
            let data = [UInt8.random(in: 0...1, using: &random) == 0 ? 0x90 : 0x93, 0x68, 0x76, 0x63, 0x31] + random.bytes(Int.random(in: 0..<80, using: &random))
            do { _ = try media.video(data, timestampMs: 0) } catch { #expect(error is UnsupportedMedia) }
        }
        // 正しい形の中身を1バイトずつ壊しても、落ちない。
        let clip = try Self.small.get()
        for at in 0..<clip.video.sps.count {
            for value in stride(from: 0, through: 255, by: 5) {
                var sps = [UInt8](clip.video.sps)
                sps[at] = UInt8(value)
                do { _ = try SpsSize.of(sps) } catch { #expect(error is ProtocolError) }
            }
        }
    }

    @Test func 間違いを数えるのは相手ごとで_時間がたてば許す() {
        var gate = KeyGate()
        for _ in 0..<4 { gate.onAttempt("192.168.1.9", right: false, nowMs: 0) }
        #expect(!gate.isBlocked("192.168.1.9", nowMs: 0))
        gate.onAttempt("192.168.1.9", right: false, nowMs: 0)
        #expect(gate.isBlocked("192.168.1.9", nowMs: 0))
        #expect(!gate.isBlocked("192.168.1.10", nowMs: 0))
        #expect(!gate.isBlocked("192.168.1.9", nowMs: KeyGate.blockMs + 1))
        #expect(RtmpReceiver.isSame("ab12", "ab12"))
        #expect(!RtmpReceiver.isSame("ab13", "ab12"))
        #expect(!RtmpReceiver.isSame("ab1", "ab12"))
    }
}
#endif
