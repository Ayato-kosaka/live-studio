import Foundation
import Synchronization

/// 1日ぶんの使った量。`date` は太平洋時間の日付（例 `2026-12-30`）。
public struct QuotaUsage: Codable, Equatable, Sendable {
    public var date: String
    public var used: Int
    public var exhausted: Bool

    public init(date: String, used: Int, exhausted: Bool = false) {
        self.date = date
        self.used = used
        self.exhausted = exhausted
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(date: try c.value(.date), used: try c.value(.used), exhausted: try c.value(.exhausted, or: false))
    }
}

public protocol QuotaStore: Sendable {
    /// 無い・壊れているなら nil。
    func load() -> QuotaUsage?

    /// すぐ戻る。書けなくても知らせない（数が少しずれるだけで、配信を止める理由にならない）。
    func save(_ usage: QuotaUsage)
}

/// 1つのファイルに残す。書いている途中で電源が落ちても、前の内容が残る。
public final class FileQuotaStore: QuotaStore {
    private let file: URL
    private let lane = FileLane("quota")

    public init(file: URL) {
        self.file = file
    }

    public func load() -> QuotaUsage? {
        lane.runSync {
            (try? Data(contentsOf: file)).flatMap { try? LiveCasterJSON.decode(QuotaUsage.self, from: $0) }
        }
    }

    public func save(_ usage: QuotaUsage) {
        lane.enqueue { [file] in
            try? AtomicFile.write(LiveCasterJSON.encode(usage), to: file)
        }
    }
}

/// `QuotaLedger` の実装。アプリで1つだけ作り、コメントの取得と配信枠の操作の両方に渡す。
public final class DailyQuotaLedger: QuotaLedger {
    /// YouTube が既定で割り当てる量。
    public static let defaultDailyLimit = 10_000

    private static let pacific: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        // 時間帯の一覧が無い端末は無いが、無いときは夏時間を考えない太平洋時間にする。
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? TimeZone(secondsFromGMT: -8 * 3_600) ?? .gmt
        return calendar
    }()

    private let clock: any LiveClock
    private let store: any QuotaStore
    private let usage: Mutex<QuotaUsage>
    private let limit: Atomic<Int>

    /// この1台が1日に使ってよい量。遠隔の設定（`quotaPerDevice`）で変わる。
    public var dailyLimit: Int { limit.load(ordering: .relaxed) }

    public func setDailyLimit(_ units: Int) { limit.store(max(units, 1), ordering: .relaxed) }

    public init(clock: any LiveClock, store: any QuotaStore, dailyLimit: Int = DailyQuotaLedger.defaultDailyLimit) {
        self.clock = clock
        self.store = store
        limit = Atomic(max(dailyLimit, 1))
        usage = Mutex(store.load() ?? QuotaUsage(date: Self.day(clock.epochMs()), used: 0))
    }

    public func record(_ method: ApiMethod) {
        change { $0.used += method.units }
    }

    public func remaining() -> Int {
        usage.withLock { usage in
            roll(&usage)
            return usage.exhausted ? 0 : max(dailyLimit - usage.used, 0)
        }
    }

    public func resetsAtEpochMs() -> Int64 {
        let now = Date(timeIntervalSince1970: Double(clock.epochMs()) / 1_000)
        let today = Self.pacific.startOfDay(for: now)
        // 夏時間の境目の日は23時間か25時間なので、暦で数える。
        let tomorrow = Self.pacific.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
        return Int64(tomorrow.timeIntervalSince1970 * 1_000)
    }

    public func markExhausted() {
        change { $0.exhausted = true }
    }

    private func change(_ body: (inout QuotaUsage) -> Void) {
        usage.withLock { usage in
            roll(&usage)
            body(&usage)
            // 錠の中で頼む（後の数が先に書かれないように）。書くのは裏の列なので待たない。
            store.save(usage)
        }
    }

    /// 日付が変わっていたら 0 から数える。
    private func roll(_ usage: inout QuotaUsage) {
        let today = Self.day(clock.epochMs())
        if usage.date != today { usage = QuotaUsage(date: today, used: 0) }
    }

    private static func day(_ epochMs: Int64) -> String {
        let parts = pacific.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(epochMs) / 1_000))
        func padded(_ value: Int?, _ width: Int) -> String {
            let text = String(value ?? 0)
            return String(repeating: "0", count: max(width - text.count, 0)) + text
        }
        return "\(padded(parts.year, 4))-\(padded(parts.month, 2))-\(padded(parts.day, 2))"
    }
}
