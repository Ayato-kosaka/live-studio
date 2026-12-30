import Foundation
import LiveCore

/// 録画（F-12）。配信用に符号化したデータを受け取り、専用のスレッドでファイルに書く。
///
/// 受け取る側は待たない。書き込みが遅れて `maxQueuedBytes` を超えたら、録画の映像だけを次のキーフレームまで飛ばす。
/// 録画がどう失敗しても、配信には何も起きない（OW-015）。
public final class Recorder: EncodedFrameSink {
    private enum Item {
        case video(VideoFormat)
        case audio(AudioFormat)
        case frame(EncodedFrame)
        case end
    }

    private struct Queue {
        var items: [Item] = []
        var bytes = 0
        var ended = false
        /// 溢れたので、次のキーフレームまで受け取らない。
        var skipping = false
    }

    /// 6Mbps で約20秒ぶん。
    static let maxQueuedBytes = 16 * 1_024 * 1_024
    static let temporary = "part"
    private static let safetyBytes: Int64 = 50 * 1_024 * 1_024

    private let condition = NSCondition()
    /// `condition` を取っているあいだだけ触る。
    private nonisolated(unsafe) var queue = Queue()
    private let finished = DispatchGroup()

    public init(
        config: RecordingConfig,
        clock: any LiveClock = SystemLiveClock(),
        freeBytes: @escaping @Sendable (URL) -> Int64 = Recorder.availableBytes,
        onState: @escaping @Sendable (RecordingState) -> Void
    ) {
        finished.enter()
        let thread = Thread { [self] in
            Work(config: config, clock: clock, freeBytes: freeBytes, onState: onState, next: take).run()
            condition.withLock { queue = Queue(ended: true) }
            finished.leave()
        }
        thread.name = "recorder"
        thread.qualityOfService = .utility
        thread.start()
    }

    /// 本体が大きな動画や写真に使えるとみなす空き。後から作り直せるものは OS が消して空けてくれる分も入る。
    @Sendable public static func availableBytes(_ directory: URL) -> Int64 {
        #if canImport(Darwin)
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
        #else
        let values = try? FileManager.default.attributesOfFileSystem(forPath: directory.path)
        return (values?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        #endif
    }

    public func onVideoFormat(_ format: VideoFormat) { offer(.video(format)) }

    public func onAudioFormat(_ format: AudioFormat) { offer(.audio(format)) }

    public func onFrame(_ frame: EncodedFrame) { offer(.frame(frame)) }

    private func offer(_ item: Item) {
        condition.withLock {
            guard !queue.ended else { return }
            if case .frame(let frame) = item {
                if queue.skipping {
                    let canResume = frame.kind == .video && frame.isKeyFrame && queue.bytes <= Self.maxQueuedBytes / 2
                    if !canResume { return }
                    queue.skipping = false
                }
                if queue.bytes + frame.data.count > Self.maxQueuedBytes {
                    queue.skipping = true
                    return
                }
                queue.bytes += frame.data.count
            }
            queue.items.append(item)
            condition.signal()
        }
    }

    /// 残りを書き終えて閉じる。終わったら `.finished` が出る。
    public func stop() async {
        condition.withLock {
            if !queue.ended {
                queue.items.append(.end)
                queue.ended = true
                condition.signal()
            }
        }
        await withCheckedContinuation { done in finished.notify(queue: .global()) { done.resume() } }
    }

    /// 届いている分をまとめて取り出す。無ければ待つ。
    private func take() -> [Item] {
        condition.lock()
        defer { condition.unlock() }
        while queue.items.isEmpty { condition.wait() }
        defer {
            queue.items.removeAll(keepingCapacity: true)
            queue.bytes = 0
        }
        return queue.items
    }

    // MARK: - 録画のスレッドだけで動くところ

    private struct NoSpace: Error {}

    private struct Part {
        let file: URL
        let temporary: URL
        let writer: Mp4Writer
        let baseUs: Int64
    }

    private final class Work {
        private let config: RecordingConfig
        private let clock: any LiveClock
        private let freeBytes: (URL) -> Int64
        private let onState: (RecordingState) -> Void
        private let next: () -> [Item]
        private let startedAtMs: Int64
        private let name: String
        private var files: [URL] = []
        private var video: VideoFormat?
        private var audio: AudioFormat?
        private var part: Part?
        private var number = 0
        private var bytes: Int64 = 0
        private var reportedAtMs: Int64?

        init(
            config: RecordingConfig, clock: any LiveClock, freeBytes: @escaping (URL) -> Int64,
            onState: @escaping (RecordingState) -> Void, next: @escaping () -> [Item]
        ) {
            self.config = config
            self.clock = clock
            self.freeBytes = freeBytes
            self.onState = onState
            self.next = next
            startedAtMs = clock.monotonicMs()
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyyMMdd-HHmmss"
            name = format.string(from: Date(timeIntervalSince1970: Double(clock.epochMs()) / 1_000))
        }

        func run() {
            var failure: RecordingFailure?
            do {
                try prepare()
                try report(force: true)
                while try next().allSatisfy(handle) {}
                try closePart()
            } catch is NoSpace {
                failure = .noSpace
            } catch {
                failure = freeBytes(config.directory) < Recorder.safetyBytes ? .noSpace : .writeError
            }
            if failure != nil { try? closePart() }
            onState(.finished(files: files, failure: failure))
        }

        /// 終わりなら false。
        private func handle(_ item: Item) throws -> Bool {
            switch item {
            case .video(let format):
                // MP4 の1本の中で大きさは変えられない。次のキーフレームから新しい1本にする。
                try closePart()
                video = format
            case .audio(let format):
                try closePart()
                audio = format
            case .frame(let frame): try write(frame)
            case .end: return false
            }
            return true
        }

        private func prepare() throws {
            let manager = FileManager.default
            try manager.createDirectory(at: config.directory, withIntermediateDirectories: true)
            // 前回、書いている途中で落ちた残り。再生できないので場所を空ける。
            for file in try manager.contentsOfDirectory(at: config.directory, includingPropertiesForKeys: nil)
            where file.pathExtension == Recorder.temporary {
                try? manager.removeItem(at: file)
            }
            try checkSpace()
        }

        private func checkSpace() throws {
            if freeBytes(config.directory) < config.minFreeBytes { throw NoSpace() }
        }

        private func write(_ frame: EncodedFrame) throws {
            if frame.kind == .video, frame.isKeyFrame,
               part.map({ frame.ptsUs - $0.baseUs >= config.splitEveryMs * 1_000 }) ?? true {
                try closePart()
                try openPart(frame.ptsUs)
            }
            // 映像のキーフレームが来るまでの音は、始まりの絵が無いので入れない。
            guard let part, frame.ptsUs >= part.baseUs else { return }
            try part.writer.write(frame, ptsUs: frame.ptsUs - part.baseUs)
            bytes += Int64(frame.data.count)
            try report(force: false)
        }

        private func openPart(_ baseUs: Int64) throws {
            guard let video, let audio else { return }
            try checkSpace()
            number += 1
            let digits = number < 10 ? "0\(number)" : "\(number)"
            let file = config.directory.appendingPathComponent("live-\(name)-\(digits).mp4")
            let temporary = file.appendingPathExtension(Recorder.temporary)
            part = Part(file: file, temporary: temporary, writer: try Mp4Writer(temporary, video: video, audio: audio), baseUs: baseUs)
        }

        /// 再生できる形に閉じてから、正しい名前に変える。途中で落ちたものと見分けるため。
        private func closePart() throws {
            guard let closing = part else { return }
            part = nil
            do {
                try closing.writer.finish()
                try FileManager.default.moveItem(at: closing.temporary, to: closing.file)
            } catch {
                closing.writer.abandon()
                try? FileManager.default.removeItem(at: closing.temporary)
                throw error
            }
            files.append(closing.file)
        }

        /// 1秒ごとに、空きを確かめて状態を知らせる。
        private func report(force: Bool) throws {
            let now = clock.monotonicMs()
            if !force, let last = reportedAtMs, now - last < 1_000 { return }
            reportedAtMs = now
            try checkSpace()
            let kbps = Int64((video?.bitrateKbps ?? 0) + (audio?.bitrateKbps ?? 0))
            let left = max(0, freeBytes(config.directory) - config.minFreeBytes)
            onState(.on(
                startedAtMs: startedAtMs, bytes: bytes, part: max(1, number),
                remainingSec: kbps == 0 ? .max : left * 8 / (kbps * 1_000)
            ))
        }
    }
}
