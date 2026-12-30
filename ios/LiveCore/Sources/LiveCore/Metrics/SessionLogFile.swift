import Foundation

/// 記録のファイル（JSON Lines）の読み書きの形。1行目が `SessionHeader`。
///
/// どの読み方も1行ずつ進み、全部をメモリに持たない。壊れた行（落ちたときに途中で切れた最後の行など）は、その行だけ捨てる。
enum SessionLogFile {
    static func encode(_ record: LogRecord) throws -> Data {
        try LiveCasterJSON.encode(record)
    }

    /// 読めない、または1行目が `SessionHeader` でなければ投げる。
    static func header(_ file: URL) throws -> SessionHeader {
        var lines = try LineReader(file)
        defer { lines.close() }
        guard let line = try lines.next(), case .header(let header)? = decode(line) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return header
    }

    static func summarize(_ file: URL) throws -> SessionSummary {
        var accumulator = SummaryAccumulator(header: try header(file))
        try forEachRecord(file) { _, record in accumulator.add(record) }
        return accumulator.summary()
    }

    static func export(_ file: URL, header: SessionHeader, summary: SessionSummary, to target: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard files.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let out = try FileHandle(forWritingTo: target)
        do {
            var pending = Data(#"{"header":"#.utf8)
            pending += try LiveCasterJSON.encode(header)
            pending += Data(#","summary":"#.utf8)
            pending += try LiveCasterJSON.encode(summary)
            pending += Data(#","records":["#.utf8)
            if files.fileExists(atPath: file.path) {
                var isFirst = true
                try forEachRecord(file) { line, record in
                    if case .header = record { return }
                    pending += Data((isFirst ? "\n" : ",\n").utf8)
                    pending += line
                    isFirst = false
                    if pending.count >= 64 * 1024 {
                        try out.write(contentsOf: pending)
                        pending.removeAll(keepingCapacity: true)
                    }
                }
            }
            pending += Data("\n]}\n".utf8)
            try out.write(contentsOf: pending)
            try out.close()
        } catch {
            try? out.close()
            try? files.removeItem(at: target)
            throw error
        }
    }

    /// YouTube から受け取った数を除いて書き直す。途中で失敗したら、元のまま残る。
    static func removeYouTube(_ file: URL) throws {
        let files = FileManager.default
        let rewritten = file.appendingPathExtension("tmp")
        guard files.createFile(atPath: rewritten.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? files.removeItem(at: rewritten) }
        let out = try FileHandle(forWritingTo: rewritten)
        do {
            var pending = Data()
            try forEachRecord(file) { line, record in
                switch record {
                case .header(var header):
                    header.withoutYouTube = true
                    pending += try encode(.header(header))
                case .sample(var sample):
                    sample.viewers = nil
                    sample.chatReceived = 0
                    pending += try encode(.sample(sample))
                case .mark: pending += line
                }
                pending.append(UInt8(ascii: "\n"))
                if pending.count >= 64 * 1024 {
                    try out.write(contentsOf: pending)
                    pending.removeAll(keepingCapacity: true)
                }
            }
            try out.write(contentsOf: pending)
            try out.close()
        } catch {
            try? out.close()
            throw error
        }
        _ = try files.replaceItemAt(file, withItemAt: rewritten)
    }

    private static func forEachRecord(_ file: URL, _ body: (Data, LogRecord) throws -> Void) throws {
        var lines = try LineReader(file)
        defer { lines.close() }
        while let line = try lines.next() {
            if let record = decode(line) { try body(line, record) }
        }
    }

    private static func decode(_ line: Data) -> LogRecord? {
        try? LiveCasterJSON.decode(LogRecord.self, from: line)
    }
}
