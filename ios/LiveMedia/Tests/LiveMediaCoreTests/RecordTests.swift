import Foundation
import LiveCore
import LiveCoreTesting
import LiveStream
import LiveStreamTesting
import Testing
@testable import LiveMediaCore

private final class Sink: EncodedFrameSink {
    let got = Collected<String>()
    func onVideoFormat(_ format: VideoFormat) { got.append("v\(format.width)") }
    func onAudioFormat(_ format: AudioFormat) { got.append("a") }
    func onFrame(_ frame: EncodedFrame) { got.append("\(frame.kind == .video ? (frame.isKeyFrame ? "K" : "P") : "s")\(frame.ptsUs / 1_000)") }
}

@Suite struct SinkHubTests {
    @Test func 途中から足した受け手にも_形のあとキーフレームから渡す() {
        let asked = Collected<Bool>()
        let hub = SinkHub { asked.append(true) }
        let (first, late) = (Sink(), Sink())
        hub.add(first)
        hub.onVideoFormat(videoFormat())
        hub.onAudioFormat(audioFormat())
        hub.onFrame(audioFrame(0))
        hub.onFrame(videoFrame(1, key: true))
        hub.add(late)
        hub.add(late)
        #expect(asked.all.count == 1)
        hub.onFrame(videoFrame(2))
        hub.onFrame(audioFrame(3))
        hub.onFrame(videoFrame(4, key: true))
        hub.remove(first)
        hub.onFrame(audioFrame(5))
        #expect(first.got.all == ["v1920", "a", "K1", "P2", "s3", "K4"])
        #expect(late.got.all == ["v1920", "a", "K4", "s5"])
    }

    @Test func 形が変わったら_次のキーフレームまで映像を渡さず_同じ形なら何もしない() {
        let hub = SinkHub {}
        let sink = Sink()
        hub.add(sink)
        hub.onVideoFormat(videoFormat())
        hub.onAudioFormat(audioFormat())
        hub.onFrame(videoFrame(1, key: true))
        hub.onVideoFormat(videoFormat())
        hub.onFrame(videoFrame(2))
        hub.onVideoFormat(videoFormat(1_280, 720))
        hub.onFrame(videoFrame(3))
        hub.onFrame(audioFrame(4))
        hub.onFrame(videoFrame(5, key: true))
        #expect(sink.got.all == ["v1920", "a", "K1", "P2", "v1280", "s4", "K5"])
        hub.reset()
        hub.onFrame(videoFrame(6, key: true))
        #expect(sink.got.all.count == 7)
    }
}

@Suite struct SampleFormatTests {
    @Test func 長さ区切りと開始符号区切りを_行き来しても中身が変わらない() throws {
        let annexB = Data([0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x65, 9, 8, 0, 0, 0, 1, 0x65, 7])
        let prefixed = SampleFormat.lengthPrefixed(annexB, codec: .h264)
        #expect(prefixed == Data([0, 0, 0, 3, 0x65, 9, 8, 0, 0, 0, 2, 0x65, 7]))
        let back = prefixed.withUnsafeBytes { SampleFormat.annexB($0, lengthBytes: 4, codec: .h264) }
        #expect(back == Data([0, 0, 0, 1, 0x65, 9, 8, 0, 0, 0, 1, 0x65, 7]))
        // 符号化器が混ぜてきた SPS は落とす。壊れた長さは使わない。
        #expect(Data([0, 0, 0, 1, 0x67]).withUnsafeBytes { SampleFormat.annexB($0, lengthBytes: 4, codec: .h264) } == nil)
        #expect(Data([0, 0, 0, 9, 0x65]).withUnsafeBytes { SampleFormat.annexB($0, lengthBytes: 4, codec: .h264) } == nil)
        #expect(Data([0, 0]).withUnsafeBytes { SampleFormat.annexB($0, lengthBytes: 4, codec: .h264) } == nil)
    }
}

@Suite(.serialized) struct RecorderTests {
    private let directory = Ffmpeg.temporary("rec")

    private func record(
        split: Int64 = 60_000, free: @escaping @Sendable (URL) -> Int64 = { _ in 10_000_000_000 }, _ feed: (Recorder) async throws -> Void
    ) async throws -> (files: [URL], failure: RecordingFailure?, states: [RecordingState]) {
        let states = Collected<RecordingState>()
        let recorder = Recorder(config: RecordingConfig(directory: directory, splitEveryMs: split), freeBytes: free) { states.append($0) }
        try await feed(recorder)
        await recorder.stop()
        guard case .finished(let files, let failure)? = states.all.last else { throw ContractError("終わりが出ていない") }
        return (files, failure, states.all)
    }

    private func start(_ recorder: Recorder, _ clip: Clip) {
        recorder.onVideoFormat(clip.video)
        recorder.onAudioFormat(clip.audio)
    }

    @Test(arguments: [VideoCodec.h264, .hevc])
    func 録画したファイルは_中身も時刻も元のまま再生できる(_ codec: VideoCodec) async throws {
        let clip = try Clip.make(codec: codec, seconds: 4, kbps: 800)
        let result = try await record { recorder in
            start(recorder, clip)
            clip.frames.forEach(recorder.onFrame)
        }
        #expect(result.failure == nil && result.files.count == 1)
        let file = try #require(result.files.first)
        #expect(file.lastPathComponent.wholeMatch(of: /live-\d{8}-\d{6}-01\.mp4/) != nil)
        #expect(try Ffmpeg.decodeErrors(file) == "")
        let (got, sent) = (try Ffmpeg.probe(file), clip.frames)
        #expect(got.streams.count == 2)
        for kind in [EncodedFrame.Kind.video, .audio] {
            let (packets, frames) = (got.of(kind), sent.filter { $0.kind == kind })
            #expect(packets.count == frames.count)
            #expect(packets.map(\.isKey) == frames.map(\.isKeyFrame))
            let base = sent[0].ptsUs / 1_000
            let worst = zip(packets, frames).map { abs($0.ptsMs - ($1.ptsUs / 1_000 - base)) }.max() ?? 99
            #expect(worst <= 1, "\(kind) のずれ \(worst) ミリ秒")
        }
    }

    @Test func 決めた長さで分け_どの1本も頭から再生できる() async throws {
        let clip = try Clip.make(seconds: 5, kbps: 500)
        let result = try await record(split: 2_000) { recorder in
            start(recorder, clip)
            clip.frames.forEach(recorder.onFrame)
        }
        #expect(result.files.count == 3)
        for file in result.files {
            #expect(try Ffmpeg.decodeErrors(file) == "")
            let first = try #require(Ffmpeg.probe(file).of(.video).first)
            #expect(first.isKey && first.ptsMs == 0)
        }
        #expect(try result.files.reduce(0) { try $0 + Ffmpeg.probe($1).of(.video).count } == clip.frames.filter { $0.kind == .video }.count)
    }

    @Test func 解像度が変わったら新しい1本にする() async throws {
        let (large, small) = (try Clip.make(seconds: 2, kbps: 500), try Clip.make(width: 320, height: 180, seconds: 2, kbps: 200))
        let result = try await record { recorder in
            start(recorder, large)
            large.frames.forEach(recorder.onFrame)
            recorder.onVideoFormat(small.video)
            try small.shifted(large.durationMs).forEach(recorder.onFrame)
        }
        #expect(result.failure == nil && result.files.count == 2)
        for file in result.files { #expect(try Ffmpeg.decodeErrors(file) == "") }
    }

    @Test func 空きが足りなくなったら_そこまでを再生できる形で残して終える() async throws {
        let clip = try Clip.make(seconds: 2, kbps: 500)
        let space = Collected<Int>()
        let result = try await record(free: { _ in
            space.append(1)
            // 始めるときと1本目を開くときは足りている。
            return space.all.count <= 4 ? 2_000_000_000 : 900_000_000
        }) { recorder in
            start(recorder, clip)
            clip.frames.forEach(recorder.onFrame)
            try await Task.sleep(for: .milliseconds(1_100))
            try clip.shifted(clip.durationMs).forEach(recorder.onFrame)
        }
        #expect(result.failure == .noSpace && result.files.count == 1)
        #expect(try Ffmpeg.decodeErrors(result.files[0]) == "")
    }

    @Test func 置き場が作れなければ失敗を知らせるだけで_受け取り続けても困らない() async throws {
        let file = Ffmpeg.temporary("txt")
        try Data("x".utf8).write(to: file)
        let states = Collected<RecordingState>()
        let recorder = Recorder(config: RecordingConfig(directory: file.appendingPathComponent("sub"))) { states.append($0) }
        for i in 0..<100 { recorder.onFrame(videoFrame(Int64(i), key: true)) }
        await recorder.stop()
        guard case .finished(let files, let failure)? = states.all.last else { return #expect(Bool(false)) }
        #expect(files.isEmpty && failure != nil)
    }

    @Test func 前回の書きかけを消し_録れた分は残す() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let (left, kept) = (directory.appendingPathComponent("live-x-01.mp4.part"), directory.appendingPathComponent("live-x-00.mp4"))
        for file in [left, kept] { try Data([1]).write(to: file) }
        let result = try await record { _ in }
        #expect(result.files.isEmpty && result.failure == nil)
        #expect(!FileManager.default.fileExists(atPath: left.path) && FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func 書き込みが追い付かなければ_録画の映像だけを飛ばし_メモリを使い切らない() async throws {
        // 空きを調べるところで止めて、書けない状態を作る。
        let gate = DispatchSemaphore(value: 0)
        let result = try await record(free: { _ in
            gate.wait()
            gate.signal()
            return 10_000_000_000
        }) { recorder in
            recorder.onVideoFormat(videoFormat())
            recorder.onAudioFormat(audioFormat())
            for i in 0..<60 as Range<Int64> { recorder.onFrame(videoFrame(i * 33, key: i % 30 == 0, size: 1_000_000)) }
            gate.signal()
        }
        // 16MB で溢れ、そのあとは空きができるまで次のキーフレームも受けない。
        #expect(result.failure == nil && result.files.count == 1)
        #expect(try Ffmpeg.probe(result.files[0]).of(.video).count == 16)
    }
}
