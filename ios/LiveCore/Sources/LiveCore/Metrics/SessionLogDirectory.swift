import Foundation

/// 記録の置き場。1配信1ファイル（`<sessionId>.jsonl`）。途中で落ちた回の記録も、同じように読める。
public final class SessionLogDirectory: Sendable {
    private static let suffix = ".jsonl"

    private let directory: URL
    private let lane = FileLane("session-logs")

    public init(directory: URL) {
        self.directory = directory
    }

    /// 新しい記録を始める。`sessionId` は英数字と `_` `-` で64字まで。
    public func create(_ header: SessionHeader) throws -> any SessionLog {
        FileSessionLog(file: try file(header.sessionId), header: header)
    }

    /// 新しい順。読めないファイルは入れない。
    public func list() async -> [SessionHeader] {
        await lane.run { [self] in entries().map(\.header) }
    }

    /// 無い、または読めなければ投げる。
    public func summary(sessionId: String) async throws -> SessionSummary {
        let source = try file(sessionId)
        return try await lane.run { try SessionLogFile.summarize(source) }
    }

    /// 終わった回を書き出す。形は `SessionLog.export` と同じ。
    public func export(sessionId: String, to target: URL) async throws {
        let source = try file(sessionId)
        try await lane.run {
            let summary = try SessionLogFile.summarize(source)
            try SessionLogFile.export(source, header: summary.header, summary: summary, to: target)
        }
    }

    public func delete(sessionId: String) async throws {
        let source = try file(sessionId)
        await lane.run { try? FileManager.default.removeItem(at: source) }
    }

    /// 古い回から消して、`maxSessions` 回・`maxBytes` に収める。いちばん新しい回は、大きくても残す。配信を始める前に呼ぶ。
    public func prune(maxSessions: Int = 50, maxBytes: Int64 = 500_000_000) async {
        await lane.run { [self] in
            dropHalfWritten()
            var bytes: Int64 = 0
            for (i, entry) in entries().enumerated() {
                bytes += entry.bytes
                if i > 0, i >= maxSessions || bytes > maxBytes { try? FileManager.default.removeItem(at: entry.file) }
            }
        }
    }

    /// `startedBeforeEpochMs` より前に始まった回から、YouTube から受け取った数を消す（仕様8章）。熱や回線の計測は残す。
    /// `startedAfterEpochMs` より後に始まった回からも消す（時計が進んでいたときの回は、いつまでも古くならない）。
    /// 書いている途中の回には使わない。
    public func forgetYouTube(startedBeforeEpochMs: Int64, startedAfterEpochMs: Int64 = .max) async {
        await lane.run { [self] in
            dropHalfWritten()
            for entry in entries() where entry.header.startedAtEpochMs < startedBeforeEpochMs || entry.header.startedAtEpochMs > startedAfterEpochMs {
                Self.removeYouTube(entry.header, entry.file)
            }
            // 頭の行が壊れていて、始まった時刻も中身も分からない回。
            for file in files() where (try? SessionLogFile.header(file)) == nil {
                let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let changed, changed.timeIntervalSince1970 * 1_000 < Double(startedBeforeEpochMs) { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    /// 1回ぶんだけ消す。
    public func forgetYouTube(sessionId: String) async {
        guard let source = try? file(sessionId) else { return }
        await lane.run { if let header = try? SessionLogFile.header(source) { Self.removeYouTube(header, source) } }
    }

    private static func removeYouTube(_ header: SessionHeader, _ file: URL) {
        if header.withoutYouTube { return }
        do {
            try SessionLogFile.removeYouTube(file)
        } catch {
            // 書き直す空きが無い。持ち続けるより、その回の記録を手放す。
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// 書き直している途中で落ちた残り。YouTube の数が入りうる。
    private func dropHalfWritten() {
        for file in files(".jsonl.tmp") { try? FileManager.default.removeItem(at: file) }
    }

    private struct Entry {
        let header: SessionHeader
        let file: URL
        let bytes: Int64
    }

    private func files(_ ending: String = SessionLogDirectory.suffix) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(ending) }
    }

    private func entries() -> [Entry] {
        files().compactMap { file in
            guard let header = try? SessionLogFile.header(file) else { return nil }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return Entry(header: header, file: file, bytes: Int64(size))
        }
        .sorted { $0.header.startedAtEpochMs > $1.header.startedAtEpochMs }
    }

    /// ファイル名にそのまま使うので、置き場の外を指せないようにする。
    private func file(_ sessionId: String) throws -> URL {
        let allowed = sessionId.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "_"), UInt8(ascii: "-"): true
            default: false
            }
        }
        try require(allowed && (1...64).contains(sessionId.utf8.count), "記録の番号が正しくない")
        return directory.appendingPathComponent(sessionId + Self.suffix)
    }
}
