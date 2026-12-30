import Foundation

/// 時刻の口。判断のコードは時計を自分で読まず、ここから受け取る（試験で時刻を進めるため）。
///
/// - `monotonicMs`: 端末の起動からの経過にあたる、戻らない時計。間隔・待ち時間・制御の判断は必ずこちら。消灯中も進む
/// - `epochMs`: 壁時計（1970年からのミリ秒）。割り当ての日付・記録の開始時刻だけに使う。利用者の操作や時刻合わせで飛ぶ
public protocol LiveClock: Sendable {
    func monotonicMs() -> Int64

    func epochMs() -> Int64

    /// `ms` だけ待つ。取り消されたら `CancellationError` を投げる。0 以下ならすぐ戻る。
    func sleep(ms: Int64) async throws
}

/// 端末の時計。
public struct SystemLiveClock: LiveClock {
    private let origin = ContinuousClock.now

    public init() {}

    public func monotonicMs() -> Int64 {
        let elapsed = (ContinuousClock.now - origin).components
        return elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
    }

    public func epochMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1_000).rounded(.down))
    }

    public func sleep(ms: Int64) async throws {
        guard ms > 0 else { return try Task.checkCancellation() }
        try await ContinuousClock().sleep(for: .milliseconds(ms))
    }
}
