import Dispatch
import Foundation
import LiveCore
import Synchronization

/// ファイルの読み書きの置き場所。並行処理のスレッド（数が少なく、待つと全体が詰まる）の外で行うため。
public protocol DiskLane: Sendable {
    /// 頼んだ順に終わる。
    func run<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result
}

public struct QueueLane: DiskLane {
    private let queue: DispatchQueue

    public init(_ name: String = "store") {
        queue = DispatchQueue(label: "app.livecaster.\(name)", qos: .utility)
    }

    public func run<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
        await withCheckedContinuation { done in
            queue.async { done.resume(returning: work()) }
        }
    }
}

/// 呼んだその場で行う。試験で、仮想の時刻と並べて動かすため。
public struct InlineLane: DiskLane {
    private let lock = NSLock()

    public init() {}

    public func run<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
        lock.withLock(work)
    }
}

/// JSON を1つ入れておくファイル。途中で落ちても前の中身が残る。読めないときは nil を返し、呼ぶ側が既定値から始める。
struct JSONFile<Value: Codable & Sendable>: Sendable {
    let url: URL

    func read() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? LiveCasterJSON.decode(Value.self, from: data)
    }

    /// 書けたら true。
    @discardableResult
    func write(_ value: Value) -> Bool {
        guard let data = try? LiveCasterJSON.encode(value) else { return false }
        return Files.write(data, to: url)
    }

    func delete() { try? FileManager.default.removeItem(at: url) }
}

enum Files {
    /// 端末を開けたあとなら、消灯中でも読み書きできる守りにする（配信中に画面が消えても記録を続けるため）。
    static func write(_ data: Data, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            #if os(iOS)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: url, options: .atomic)
            #endif
            return true
        } catch {
            return false
        }
    }
}

extension KeyedDecodingContainer {
    /// 欄が無ければ `fallback`。古い版が残した設定を、新しい版で読むため。
    func value<T: Decodable>(_ key: Key, or fallback: @autoclosure () -> T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback()
    }
}
