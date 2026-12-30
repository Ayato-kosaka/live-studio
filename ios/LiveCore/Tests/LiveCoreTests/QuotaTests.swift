import Foundation
import LiveCoreTesting
import Synchronization
import Testing

@testable import LiveCore

private final class MemoryQuota: QuotaStore {
    let usage: Mutex<QuotaUsage?>
    init(_ usage: QuotaUsage? = nil) { self.usage = Mutex(usage) }
    func load() -> QuotaUsage? { usage.withLock { $0 } }
    func save(_ new: QuotaUsage) { usage.withLock { $0 = new } }
}

@Suite("1日の割り当て")
struct QuotaTests {
    private func time(_ text: String) throws -> VirtualTime {
        VirtualTime(startEpochMs: try #require(Timestamp.parse(text)))
    }

    @Test func 使った分を数えて残し_起動し直しても続きから数える() throws {
        let clock = try time("2026-12-30T10:00:00Z")
        let store = MemoryQuota()
        let ledger = DailyQuotaLedger(clock: clock, store: store)
        ledger.record(.chatStreamList)
        ledger.record(.chatBanInsert)
        #expect(ledger.remaining() == 10_000 - ApiMethod.chatStreamList.units - ApiMethod.chatBanInsert.units)
        #expect(store.load()?.date == "2026-12-30")
        #expect(DailyQuotaLedger(clock: clock, store: store).remaining() == ledger.remaining())
    }

    @Test func 上限を配られたら_使った分はそのまま残りだけが変わる() throws {
        let ledger = DailyQuotaLedger(clock: try time("2026-12-30T10:00:00Z"), store: MemoryQuota())
        ledger.record(.chatBanInsert)
        ledger.setDailyLimit(20_000)
        #expect(ledger.remaining() == 19_800)
        ledger.setDailyLimit(100)
        #expect(ledger.remaining() == 0)
        ledger.setDailyLimit(20_000)
        ledger.markExhausted()
        #expect(ledger.remaining() == 0, "サーバーが使い切ったと言ったら、上限を上げても戻らない")
    }

    @Test func 太平洋時間の真夜中に戻る() throws {
        // 冬は UTC の 08:00。
        let clock = try time("2026-12-30T07:59:59Z")
        let ledger = DailyQuotaLedger(clock: clock, store: MemoryQuota())
        ledger.markExhausted()
        #expect(ledger.remaining() == 0)
        #expect(ledger.resetsAtEpochMs() - clock.epochMs() == 1_000)
        clock.advance(ms: 999)
        #expect(ledger.remaining() == 0)
        clock.advance(ms: 1)
        #expect(ledger.remaining() == 10_000)
        #expect(ledger.resetsAtEpochMs() - clock.epochMs() == 86_400_000)
    }

    @Test(arguments: [("2027-03-14T09:00:00Z", 22), ("2027-11-07T08:00:00Z", 24), ("2027-07-01T07:00:00Z", 24)])
    func 夏時間の境目の日も_長さを間違えない(start: String, hours: Int64) throws {
        // 3/14 は23時間の日の1時間後、11/7 は25時間の日の1時間後、7/1 は真夜中ちょうど。
        let clock = try time(start)
        let ledger = DailyQuotaLedger(clock: clock, store: MemoryQuota())
        #expect(ledger.resetsAtEpochMs() - clock.epochMs() == hours * 3_600_000)
    }

    @Test func ファイルに残り_壊れていれば0から数える() throws {
        let folder = try TemporaryFolder()
        let file = folder.url.appendingPathComponent("quota/usage.json")
        let clock = try time("2026-12-30T10:00:00Z")
        let store = FileQuotaStore(file: file)
        for _ in 0..<100 { DailyQuotaLedger(clock: clock, store: store).record(.chatList) }
        #expect(store.load() == QuotaUsage(date: "2026-12-30", used: 100 * ApiMethod.chatList.units))
        #expect(try String(contentsOf: file, encoding: .utf8) == #"{"date":"2026-12-30","exhausted":false,"used":500}"#)
        try Data("{".utf8).write(to: file)
        #expect(FileQuotaStore(file: file).load() == nil)
    }

    @Test func 間隔の決め方() throws {
        let pacer = QuotaPacer()
        #expect(pacer.periodMs(remaining: 10_000, msToReset: 86_400_000, units: 5) < 10_000)
        #expect(pacer.periodMs(remaining: 300, msToReset: 86_400_000, units: 5) == 15 * 60_000)
        #expect(pacer.periodMs(remaining: 300, msToReset: 16_000, units: 5) == 1_000, "もうすぐ戻るなら節約しない")
        #expect(pacer.canOpen(remaining: 225, units: 5))
        #expect(!pacer.canOpen(remaining: 224, units: 5))
        #expect([10_000, 4_999, 1_499].map(pacer.statisticsPeriodMs(remaining:)) == [60_000, 180_000, 600_000])
        #expect(throws: ContractError.self) { try QuotaPacer(horizonMs: 0) }
    }
}

/// 試験が終わったら消えるフォルダー。
final class TemporaryFolder: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("livecore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func names(_ sub: String = "") throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent(sub).path).sorted()
    }
}
