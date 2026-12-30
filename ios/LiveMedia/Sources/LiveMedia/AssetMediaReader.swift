#if os(iOS)
@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import LiveMediaCore
import LiveMediaParts

/// 端末の中の動画と曲を読む（F-22・BGM・通知の音）。
struct AssetMediaReader: MediaReader {
    private struct Broken: Error {}

    func kind(of file: URL) -> MediaKind? {
        if let image = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetType(image) != nil, CGImageSourceGetCount(image) > 0 { return .still }
        guard let tracks = try? Tracks(file) else { return nil }
        return tracks.video != nil ? .video : tracks.audio != nil ? .sound : nil
    }

    func play(
        _ file: URL, kind: MediaKind, fromMs: Int64, ring: PcmRing, onFrame: (any MediaImage, SourceShape) -> Void, stop: () -> Bool
    ) throws -> Int64? {
        let clock = PlayClock(fromMs: fromMs)
        do {
            return try play(file, kind, clock, ring, onFrame, stop)
        } catch let error as AVError where error.code == .operationInterrupted {
            // 裏に回ると、OS が動画の復号を止める。ファイルが壊れているのではないので、続きから流せるように位置を返す。
            return clock.positionMs
        }
    }

    private func play(
        _ file: URL, _ kind: MediaKind, _ clock: PlayClock, _ ring: PcmRing, _ onFrame: (any MediaImage, SourceShape) -> Void, _ stop: () -> Bool
    ) throws -> Int64? {
        let tracks = try Tracks(file)
        guard kind == .video, let video = tracks.video else {
            guard let audio = tracks.audio else { throw Broken() }
            return try Self.readSound(tracks.asset, audio, from: clock.start) { samples in ring.write(samples, count: samples.count / 2, giveUp: stop) }
                ? nil : clock.positionMs
        }

        // 音は別のスレッドで読む。片方が待っているあいだに、もう片方が止まらないように。
        let sound = SoundThread()
        if let audio = tracks.audio {
            sound.start { given in
                _ = try? Self.readSound(tracks.asset, audio, from: clock.start) { samples in
                    ring.write(samples, count: samples.count / 2, giveUp: given)
                }
            }
        }
        defer { sound.finish() }

        let (reader, output) = try Self.open(tracks.asset, video, from: clock.start, PixelImage.attributes(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange))
        defer { reader.cancelReading() }
        while let sample = Self.next(output) {
            guard let image = CMSampleBufferGetImageBuffer(sample) else { continue }
            let dueNs = clock.dueNs(CMSampleBufferGetPresentationTimeStamp(sample))
            while case let left = dueNs - clock.nowNs, left > 0 {
                if stop() { return clock.positionMs }
                Thread.sleep(forTimeInterval: Double(min(left, 50_000_000)) / 1_000_000_000)
            }
            if stop() { return clock.positionMs }
            onFrame(PixelImage(image), tracks.shape)
        }
        guard reader.status == .completed else { throw reader.error ?? Broken() }
        // 絵より長い音は、最後まで流す。
        while sound.isRunning {
            if stop() { return clock.positionMs }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return nil
    }

    func load(_ file: URL, maxFrames: Int) throws -> [Float] {
        let tracks = try Tracks(file)
        guard let audio = tracks.audio else { throw Broken() }
        var all: [Float] = []
        _ = try Self.readSound(tracks.asset, audio, from: .zero) { samples in
            all += samples
            return all.count < maxFrames * 2
        }
        return Array(all.prefix(maxFrames * 2))
    }

    // MARK: - 読む

    /// 48kHz・左右交互にして、順に `take` へ渡す。`take` が false を返したらやめて false を返す。
    private static func readSound(_ asset: AVURLAsset, _ track: AVAssetTrack, from start: CMTime, _ take: ([Float]) -> Bool) throws -> Bool {
        let (reader, output) = try open(asset, track, from: start, [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: AudioSpec.sampleRate, AVNumberOfChannelsKey: AudioSpec.channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        defer { reader.cancelReading() }
        while let sample = next(output) {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var samples = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size)
            try samples.withUnsafeMutableBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                try StatusError.check(CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: base))
            }
            if !samples.isEmpty, !take(samples) { return false }
        }
        guard reader.status == .completed else { throw reader.error ?? Broken() }
        return true
    }

    /// 流し終わるまで戻らないスレッドで回すので、枠組みが途中で作った物を、1つ読むたびに手放す。
    private static func next(_ output: AVAssetReaderTrackOutput) -> CMSampleBuffer? {
        autoreleasepool { output.copyNextSampleBuffer() }
    }

    private static func open(
        _ asset: AVURLAsset, _ track: AVAssetTrack, from start: CMTime, _ settings: [String: Any]
    ) throws -> (AVAssetReader, AVAssetReaderTrackOutput) {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: start, duration: .positiveInfinity)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Broken() }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Broken() }
        return (reader, output)
    }

    /// ファイルの中身。枠組みの読み込みは待てる形しか無いので、専用のスレッドから呼ぶ（画面や共通のスレッドからは呼ばない）。
    private struct Tracks {
        let asset: AVURLAsset
        var video: AVAssetTrack?
        var audio: AVAssetTrack?
        var shape = SourceShape(width: 1, height: 1)

        private final class Found: @unchecked Sendable {
            var tracks: Result<Tracks, any Error> = .failure(Broken())
        }

        private init(asset: AVURLAsset) { self.asset = asset }

        init(_ file: URL) throws {
            let found = Found()
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                do {
                    found.tracks = .success(try await Self.load(AVURLAsset(url: file)))
                } catch {
                    found.tracks = .failure(error)
                }
                done.signal()
            }
            done.wait()
            self = try found.tracks.get()
        }

        private static func load(_ asset: AVURLAsset) async throws -> Tracks {
            var tracks = Tracks(asset: asset)
            tracks.audio = try await asset.loadTracks(withMediaType: .audio).first
            guard let video = try await asset.loadTracks(withMediaType: .video).first else { return tracks }
            let (size, turn) = try await video.load(.naturalSize, .preferredTransform)
            tracks.video = video
            tracks.shape = SourceShape(width: Int(size.width), height: Int(size.height), rotationDeg: Int((atan2(turn.b, turn.a) * 180 / .pi).rounded()))
            return tracks
        }
    }

    /// 流している位置。始めた時刻からの実際の時間で進む。
    private struct PlayClock: Sendable {
        let fromMs: Int64
        let startedNs = Int64(DispatchTime.now().uptimeNanoseconds)

        var start: CMTime { CMTime(value: fromMs, timescale: 1_000) }
        var nowNs: Int64 { Int64(DispatchTime.now().uptimeNanoseconds) }
        var positionMs: Int64 { fromMs + (nowNs - startedNs) / 1_000_000 }

        func dueNs(_ time: CMTime) -> Int64 { startedNs + Int64(CMTimeGetSeconds(CMTimeSubtract(time, start)) * 1_000_000_000) }
    }

    /// 動画の音を読むスレッド。
    private final class SoundThread: @unchecked Sendable {
        private let condition = NSCondition()
        private var running = false
        private var givenUp = false

        var isRunning: Bool { condition.withLock { running } }

        func start(_ body: @escaping @Sendable (_ givenUp: () -> Bool) -> Void) {
            condition.withLock { running = true }
            Thread.detachNewThread { [self] in
                autoreleasepool { body { condition.withLock { givenUp } } }
                condition.withLock {
                    running = false
                    condition.broadcast()
                }
            }
        }

        /// やめさせて、終わるまで待つ。
        func finish() {
            condition.withLock {
                givenUp = true
                while running { condition.wait() }
            }
        }
    }
}
#endif
