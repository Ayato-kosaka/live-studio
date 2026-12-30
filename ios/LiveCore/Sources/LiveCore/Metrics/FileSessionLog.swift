import Foundation
import Synchronization

/// `SessionLog` のファイル版。書くのは裏の1本の列だけで、`append`・`mark` は列に入れてすぐ返る。
///
/// まとめは受け取った時点で数えるので、書けなくなっても、まとめ画面の数字は最後まで正しい。
public final class FileSessionLog: SessionLog {
    /// 1秒に1行なので、保存先が10分ほど止まっても取りこぼさない。
    private static let capacity = 600
    private static let maxDetailChars = 80

    public let header: SessionHeader

    private struct State {
        var accumulator: SummaryAccumulator
        var finished = false
        var isHealthy = true
        /// 列に入れて、まだ書いていない行の数。
        var waiting = 0
    }

    private let state: Mutex<State>
    private let writer: Writer
    private let lane: FileLane
    private let file: URL

    public convenience init(file: URL, header: SessionHeader) {
        self.init(file: file, header: header, lane: FileLane("session-log"))
    }

    init(file: URL, header: SessionHeader, lane: FileLane) {
        self.file = file
        self.header = header
        self.lane = lane
        writer = Writer(file: file)
        state = Mutex(State(accumulator: SummaryAccumulator(header: header)))
        state.withLock { enqueue(.header(header), &$0) }
    }

    public var isHealthy: Bool { state.withLock { $0.isHealthy } }

    public func append(_ sample: MetricSample) {
        accept(.sample(sample.finite()))
    }

    /// 記録は書き出して人に見せるもの。例外の文などに混ざった URL（鍵が入っていることがある）を残さない。
    public func mark(_ mark: SessionMark) {
        var safe = mark
        safe.detail = String(mark.detail.prefix(1_000).replacing(/\S*:\/\/\S*/, with: "***").prefix(Self.maxDetailChars))
        accept(.mark(safe))
    }

    public func summary() async -> SessionSummary {
        state.withLock { $0.accumulator.summary() }
    }

    @discardableResult
    public func finish() async -> SessionSummary {
        state.withLock { $0.finished = true }
        // 列は順番どおりなので、ここまでの行を書き終えてから閉じる。
        let closed = await lane.run { [writer] in writer.close() }
        if !closed { state.withLock { $0.isHealthy = false } }
        return await summary()
    }

    public func export(to target: URL) async throws {
        try await lane.run { [self] in
            try SessionLogFile.export(file, header: header, summary: state.withLock { $0.accumulator.summary() }, to: target)
        }
    }

    private func accept(_ record: LogRecord) {
        state.withLock { state in
            guard !state.finished else { return }
            state.accumulator.add(record)
            enqueue(record, &state)
        }
    }

    /// 錠の中で列に入れる（数えた順と書く順をそろえるため）。
    private func enqueue(_ record: LogRecord, _ state: inout State) {
        // 列があふれるのは、保存先が長く止まったとき。待つと配信に響くので、その行はあきらめる。
        guard state.waiting < Self.capacity else {
            state.isHealthy = false
            return
        }
        state.waiting += 1
        lane.enqueue { [self] in
            let written = writer.write(record)
            self.state.withLock { state in
                state.waiting -= 1
                if !written { state.isHealthy = false }
            }
        }
    }

    /// 書く列の上だけで使う。
    private final class Writer: Sendable {
        private struct State: ~Copyable {
            var handle: FileHandle?
            var failed = false
        }

        private let file: URL
        private let state = Mutex(State())

        init(file: URL) {
            self.file = file
        }

        /// 1度失敗したら、あとの行だけが残って途中が抜けた記録にならないよう、もう書かない。
        func write(_ record: LogRecord) -> Bool {
            state.withLock { state in
                guard !state.failed else { return false }
                do {
                    let handle = try state.handle ?? open()
                    state.handle = handle
                    // 1行ごとに OS へ渡す。アプリだけが落ちたときは、ここまでの行が残る。
                    try handle.write(contentsOf: SessionLogFile.encode(record) + [0x0A])
                    return true
                } catch {
                    state.failed = true
                    return false
                }
            }
        }

        func close() -> Bool {
            state.withLock { state in
                defer { state.handle = nil }
                do {
                    try state.handle?.close()
                    return true
                } catch {
                    return false
                }
            }
        }

        private func open() throws -> FileHandle {
            let files = FileManager.default
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            // 前の配信の記録と番号が重なっても、上書きして消さない。
            try Data().write(to: file, options: .withoutOverwriting)
            return try FileHandle(forWritingTo: file)
        }
    }
}

extension MetricSample {
    /// JSON は NaN・無限大を書けない。測れなかった値として扱う。
    fileprivate func finite() -> MetricSample {
        func valid(_ value: Float?) -> Float? { value.flatMap { $0.isFinite ? $0 : nil } }
        var sample = self
        sample.encodedFps = valid(encodedFps) ?? 0
        sample.headroom = valid(headroom)
        sample.batteryC = valid(batteryC)
        sample.cpuPercent = valid(cpuPercent)
        return sample
    }
}
