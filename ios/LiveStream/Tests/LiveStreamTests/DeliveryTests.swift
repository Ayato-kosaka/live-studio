#if os(macOS) || os(Linux)
import Foundation
import LiveCore
import LiveStreamTesting
import Testing
@testable import LiveStream

/// 本物の RTMP 受信サーバー（ffmpeg）に送り、届いたものを ffprobe で送る前と突き合わせる。
@Suite(.serialized, .enabled(if: Ffmpeg.isInstalled), .timeLimit(.minutes(3)))
struct DeliveryTests {
    private static let h264 = Result { try Clip.make(seconds: 6, kbps: 2_000) }
    private let clip: Clip
    private let policy: ReconnectPolicy

    init() throws {
        clip = try Self.h264.get()
        policy = try ReconnectPolicy(initialDelayMs: 300, jitter: 0)
    }

    private func publisher(_ clip: Clip) -> RtmpStreamPublisher {
        let publisher = RtmpStreamPublisher(clock: SystemLiveClock(), channels: PosixChannel.Factory())
        publisher.onVideoFormat(clip.video)
        publisher.onAudioFormat(clip.audio)
        return publisher
    }

    private func start(_ publisher: RtmpStreamPublisher, _ port: Int) async throws {
        try publisher.start(PublishTarget(url: "rtmp://localhost:\(port)/live2", streamKey: Secret("e2e0-secret-key-9999")), policy: policy)
        try await publisher.wait { $0.isLive }
    }

    /// 時刻のとおりの速さ（`speed` 倍）で渡す。
    private func feed(
        _ publisher: RtmpStreamPublisher, _ frames: [EncodedFrame], speed: Double = 1, onEach: (Int64) throws -> Void = { _ in }
    ) async throws {
        let start = ContinuousClock.now
        let firstUs = frames[0].ptsUs
        for frame in frames {
            try await Task.sleep(until: start + .microseconds(Int64(Double(frame.ptsUs - firstUs) / speed)), clock: .continuous)
            publisher.onFrame(frame)
            try onEach((frame.ptsUs - firstUs) / 1_000)
        }
    }

    private func expectSame(_ sent: Probe, _ received: Probe, shiftMs: Int64 = 0) {
        #expect(sent.streams == received.streams)
        for kind in [EncodedFrame.Kind.video, .audio] {
            let expected = sent.fromFirstVideo().of(kind).map { packet in
                var packet = packet
                packet.ptsMs += shiftMs
                packet.dtsMs += shiftMs
                return packet
            }
            // 中身の指紋・時刻・順番がすべて同じなら、欠落も音ずれも無い。
            #expect(expected == received.of(kind), "\(kind)")
        }
    }

    private func expectMonotonic(_ probe: Probe) {
        for kind in [EncodedFrame.Kind.video, .audio] {
            let times = probe.of(kind).map(\.dtsMs)
            #expect(zip(times, times.dropFirst()).allSatisfy { $1 > $0 }, "\(kind) の時刻が進んでいない")
        }
    }

    private func times(_ frames: [EncodedFrame], _ kind: EncodedFrame.Kind) -> [Int64] {
        frames.filter { $0.kind == kind }.map { $0.ptsUs / 1_000 }
    }

    private func repeated(_ count: Int64) throws -> [EncodedFrame] { try (0..<count).flatMap { try clip.shifted($0 * clip.durationMs) } }

    @Test func H264とAACが_欠けも時刻のずれも無く届く() async throws {
        let port = Receiver.freePort()
        let receiver = try Receiver(port: port)
        defer { receiver.close() }
        let publisher = publisher(clip)
        try await start(publisher, port)
        try await feed(publisher, clip.frames, speed: 2)
        await publisher.stop()

        let received = try receiver.awaitEnd()
        #expect(received.streams == ["h264|640|360", "aac|48000|2"])
        expectSame(try Ffmpeg.probe(clip.file), received)
        #expect(try Ffmpeg.videoConfiguration(receiver.file).contains("MD5:"))
        #expect(try Ffmpeg.videoConfiguration(clip.file) == Ffmpeg.videoConfiguration(receiver.file))
        expectMonotonic(received)
        #expect(try Ffmpeg.decodeErrors(receiver.file) == "")
        #expect(publisher.state.value == .idle)
        #expect(publisher.stats.value.droppedVideoFrames == 0)
        #expect(publisher.stats.value.bytesSent > clip.frames.reduce(0) { $0 + $1.data.count })
    }

    @Test func HEVCも_拡張した形で欠けなく届く() async throws {
        let clip = try Clip.make(codec: .hevc, seconds: 4, kbps: 1_000)
        let port = Receiver.freePort()
        let receiver = try Receiver(port: port)
        defer { receiver.close() }
        let publisher = publisher(clip)
        try await start(publisher, port)
        try await feed(publisher, clip.frames, speed: 2)
        await publisher.stop()
        let received = try receiver.awaitEnd()
        #expect(received.streams.contains("hevc|640|360"))
        expectSame(try Ffmpeg.probe(clip.file), received)
        #expect(try Ffmpeg.decodeErrors(receiver.file) == "")
    }

    @Test func 四時間三十九分の境目をまたいでも_24時間たっても_時刻が狂わない() async throws {
        // RTMP の時刻の欄は24ビットで、16,777,215ミリ秒で足りなくなる。
        let publisher = publisher(clip)
        for shiftMs: Int64 in [16_777_215 - 3_000, 86_400_000] {
            let port = Receiver.freePort()
            let receiver = try Receiver(port: port)
            defer { receiver.close() }
            try await start(publisher, port)
            try await feed(publisher, clip.shifted(shiftMs), speed: 2)
            await publisher.stop()
            expectSame(try Ffmpeg.probe(clip.file), try receiver.awaitEnd(), shiftMs: shiftMs)
        }
    }

    @Test func 途中で解像度が変わっても_受けた側が復号できる() async throws {
        let small = try Clip.make(width: 320, height: 180, seconds: 3, kbps: 500)
        let port = Receiver.freePort()
        let receiver = try Receiver(port: port)
        defer { receiver.close() }
        let publisher = publisher(clip)
        try await start(publisher, port)
        try await feed(publisher, clip.frames, speed: 2)
        publisher.onVideoFormat(small.video)
        try await feed(publisher, small.shifted(clip.durationMs), speed: 2)
        await publisher.stop()
        _ = try receiver.awaitEnd()
        let sizes = try Ffmpeg.run(
            "ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "frame=width,height", "-of", "csv=p=0", receiver.file.path
        ).split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",")) }
        let expected = Array(repeating: "640,360", count: times(clip.frames, .video).count)
            + Array(repeating: "320,180", count: times(small.frames, .video).count)
        #expect(sizes == expected)
        #expect(try Ffmpeg.decodeErrors(receiver.file) == "")
    }

    @Test func 受信側が落ちたら_同じ鍵でつなぎ直し_キーフレームから時刻の続きを送る() async throws {
        let port = Receiver.freePort()
        let first = try Receiver(port: port)
        defer { first.close() }
        let publisher = publisher(clip)
        try await start(publisher, port)
        var second: Receiver?
        var killed = false
        let frames = try repeated(2)
        try await feed(publisher, frames) { ms in
            if !killed, ms > 4_000 {
                killed = true
                first.kill()
            }
            if second == nil, ms > 6_500 {
                guard case .reconnecting = publisher.state.value else { throw Ffmpeg.Failure("切れたと分かっていない: \(publisher.state.value)") }
                second = try Receiver(port: port)
            }
        }
        guard case .live(_, 1) = publisher.state.value else { Issue.record("\(publisher.state.value)"); return }
        await publisher.stop()
        let receiver = try #require(second)
        defer { receiver.close() }

        let after = try receiver.awaitEnd()
        let before = try Ffmpeg.probe(first.file)
        #expect(before.of(.video).count > 100)
        #expect(after.packets.map(\.dtsMs).min()! > before.packets.map(\.dtsMs).max()!)
        #expect(after.of(.video).first?.isKey == true)
        expectMonotonic(after)
        // 時刻がどちらも元のままなので、映像と音のずれは切れる前と変わらない。
        for kind in [EncodedFrame.Kind.video, .audio] {
            let received = after.of(kind).map(\.ptsMs)
            #expect(times(frames, kind).filter { $0 >= received[0] } == received, "\(kind)")
        }
        #expect(try Ffmpeg.decodeErrors(receiver.file) == "")
        #expect(publisher.stats.value.droppedVideoFrames > 0)
        #expect(publisher.stats.value.droppedAudioFrames == 0)
    }

    @Test func 回線が細くなったら_映像だけをキーフレームの手前まで捨て_音は全部届ける() async throws {
        let port = Receiver.freePort()
        let receiver = try Receiver(port: port)
        defer { receiver.close() }
        let relay = Relay(to: port)
        defer { relay.close() }
        let publisher = publisher(clip)
        try await start(publisher, relay.port)
        let frames = try repeated(4)
        var longestMs: Int64 = 0
        try await feed(publisher, frames) { ms in
            // 素材は 2Mbps。10秒のあいだ 0.6Mbps しか通らなくする。
            relay.bytesPerSecond = (3_000...13_000).contains(ms) ? 75_000 : .max
            longestMs = max(longestMs, publisher.stats.value.network.queuedMs)
        }
        guard case .live(_, 0) = publisher.state.value else { Issue.record("細いだけで切った: \(publisher.state.value)"); return }
        let stats = publisher.stats.value
        await publisher.stop()
        let received = try receiver.awaitEnd()

        let video = frames.filter { $0.kind == .video }
        let got = Set(received.of(.video).map(\.ptsMs))
        let missing = video.count { !got.contains($0.ptsUs / 1_000) }
        #expect(missing > 30, "細くした分だけ捨てているはず")
        #expect(stats.droppedVideoFrames == missing, "数えた数と、届かなかった数が同じ")
        for (previous, frame) in zip(video, video.dropFirst()) {
            let resumed = !got.contains(previous.ptsUs / 1_000) && got.contains(frame.ptsUs / 1_000)
            #expect(!resumed || frame.isKeyFrame, "\(frame.ptsUs) で参照の切れた絵を送った")
        }
        #expect(try Ffmpeg.decodeErrors(receiver.file) == "")
        #expect(times(frames, .audio) == received.of(.audio).map(\.ptsMs))
        #expect(stats.droppedAudioFrames == 0)
        expectMonotonic(received)
        #expect((2_000...7_000).contains(longestMs), "送信待ちの最長 \(longestMs)")
    }

    @Test func 黙って止まった回線は_回線が変わった知らせの後すぐ見切る() async throws {
        let port = Receiver.freePort()
        let dead = try Receiver(port: port)
        defer { dead.close() }
        let relay = Relay(to: port)
        defer { relay.close() }
        let publisher = publisher(clip)
        try await start(publisher, relay.port)
        var lostAtMs: Int64?
        var second: Receiver?
        try await feed(publisher, repeated(4)) { ms in
            if ms > 2_000, relay.bytesPerSecond != 0, lostAtMs == nil {
                relay.bytesPerSecond = 0
                publisher.onNetworkChanged()
            }
            if lostAtMs == nil, case .reconnecting = publisher.state.value {
                lostAtMs = ms
                dead.kill()
                second = try Receiver(port: port)
                relay.bytesPerSecond = .max
            }
        }
        // 端末の中の箱（256KB）が埋まるまでと、進まないのを見る3秒。
        #expect((3_000...9_000).contains(lostAtMs ?? 0), "\(lostAtMs ?? 0) で見切った")
        #expect(publisher.state.value.isLive)
        await publisher.stop()
        let receiver = try #require(second)
        defer { receiver.close() }
        #expect(try receiver.awaitEnd().of(.video).first?.isKey == true)
    }
}

extension RtmpStreamPublisher {
    func wait(seconds: Int = 20, until condition: @escaping @Sendable (PublishState) -> Bool) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [state] in for await value in state.values() where condition(value) { return } }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw Ffmpeg.Failure("状態が変わらない")
            }
            try await group.next()
            group.cancelAll()
        }
    }
}
#endif
