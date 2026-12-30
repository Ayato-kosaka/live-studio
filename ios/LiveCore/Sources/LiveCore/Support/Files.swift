import Dispatch
import Foundation

/// ファイルの読み書きを、並行処理のスレッド（数が少なく、待つと全体が詰まる）の外で行う。
/// 1つにつき1本の列なので、頼んだ順に終わる。
final class FileLane: Sendable {
    private let queue: DispatchQueue

    init(_ name: String) {
        queue = DispatchQueue(label: "app.livecaster.\(name)", qos: .utility)
    }

    func run<Result: Sendable>(_ work: @escaping @Sendable () throws -> Result) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Swift.Result(catching: work)) }
        }
    }

    func run<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    /// ここまでに頼んだ分が終わるのを、その場で待つ。起動のときだけに使う。
    func runSync<Result>(_ work: () -> Result) -> Result {
        queue.sync(execute: work)
    }

    /// 頼んだらすぐ戻る。
    func enqueue(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }
}

/// 途中で落ちても前の内容が残るように、別のファイルに書き切ってから置き換える。書き込みの順番は呼ぶ側が守る。
enum AtomicFile {
    static func write(_ data: Data, to target: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = target.appendingPathExtension("tmp")
        do {
            try data.write(to: temporary)
            let handle = try FileHandle(forWritingTo: temporary)
            // 置き換えの方だけが先に記憶装置へ届いて、中身が空になるのを防ぐ。
            do {
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            guard rename(temporary.path, target.path) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            try? files.removeItem(at: temporary)
            throw error
        }
    }
}

/// ファイルを1行ずつ読む。全部をメモリに持たない。
struct LineReader {
    private let handle: FileHandle
    private var buffer = Data()
    private var atEnd = false

    init(_ file: URL) throws {
        handle = try FileHandle(forReadingFrom: file)
    }

    /// 改行を除いた次の1行。終わりなら nil。
    mutating func next() throws -> Data? {
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                return line
            }
            if atEnd {
                guard !buffer.isEmpty else { return nil }
                defer { buffer = Data() }
                return buffer
            }
            if let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                buffer.append(chunk)
            } else {
                atEnd = true
            }
        }
    }

    func close() {
        try? handle.close()
    }
}
