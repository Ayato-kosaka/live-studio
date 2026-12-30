import Foundation
import LiveCore
import Synchronization

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// 1回の負荷試験。擬似の streamList → HTTP → 窓口 → 受け手3つと画面。部品も設定も、アプリで使うものと同じ。
public struct ChatLoadRun: Sendable {
    let load: ChatLoad
    let sampleEverySeconds: Int
    /// 受け手のうち1つを、わざとこの間隔でしか読まない遅いものにする。
    let slowReaderMs: Int64
    /// false なら `URLSession` を通さずに読む（窓口そのものの負荷を見るため）。
    let usesURLSession: Bool

    public init(load: ChatLoad, sampleEverySeconds: Int, slowReaderMs: Int64 = 60_000, usesURLSession: Bool = true) {
        self.usesURLSession = usesURLSession
        self.load = load
        self.sampleEverySeconds = sampleEverySeconds
        self.slowReaderMs = slowReaderMs
    }

    private struct Tally {
        var delays: [Int32]
        var seen: [Bool]
        var delivered = 0
        var twice = 0
        var support = 0
        var slowMissedTexts: Int64 = 0
        var slowSupport = 0
        var displayUpdates = 0
        var displayedMax = 0
    }

    private final class Book: Sendable {
        let tally: Mutex<Tally>
        init(_ count: Int) {
            tally = Mutex(Tally(delays: Array(repeating: 0, count: count), seen: Array(repeating: false, count: count)))
        }
    }

    /// `origin` は `ChatLoadServer` の接続先。`start` は、最初の投稿の時刻を負荷を出す側へ伝える。
    public func run(origin: String, start: (Int64) throws -> Void) async throws -> ChatLoadResult {
        let clock = SystemLiveClock()
        let quota = DailyQuotaLedger(clock: clock, store: NoQuotaStore())
        let transport: any HTTPTransport = usesURLSession ? URLSessionTransport() : SocketTransport()
        let sources = [ChatSourceKind.stream, .poll].map {
            YouTubeChatSource(kind: $0, transport: transport, credential: .key(Secret("load")), clock: clock, origin: origin)
        }
        let hub = DefaultChatHub(clock: clock, quota: quota, stream: sources[0], poll: sources[1])
        let total = load.totalEvents
        let book = Book(total)
        let readers = readers(of: hub, book, clock)
        defer {
            readers.forEach { $0.cancel() }
            hub.stop()
        }
        hub.start(liveChatId: ChatLoadServer.liveChatId)
        let connectBy = clock.monotonicMs() + 30_000
        while hub.state.value.connection != .live {
            if clock.monotonicMs() > connectBy { throw ContractError("30秒待っても、擬似の取得口につながらない") }
            try await clock.sleep(ms: 10)
        }

        let startMs = clock.epochMs() + 1_000
        try start(startMs)
        try await clock.sleep(ms: startMs - clock.epochMs())
        let rates = load.phases.flatMap { Array(repeating: $0.eventsPerSecond, count: $0.seconds) }
        let first = ProcessMeter.read()
        var last = first
        var samples: [ChatLoadResult.Sample] = []
        for second in stride(from: sampleEverySeconds, through: load.totalSeconds, by: sampleEverySeconds) {
            try await clock.sleep(ms: startMs + Int64(second) * 1_000 - clock.epochMs())
            let now = ProcessMeter.read()
            samples.append(.init(
                atSec: second, eventsPerSecond: rates[second - 1], received: book.tally.withLock { $0.delivered },
                rssMb: ProcessMeter.rssMb(), cpuPercent: (now.cpuSeconds - last.cpuSeconds) * 100 / (now.at - last.at),
                lagMs: hub.takeMaxDeliveryLagMs() ?? 0
            ))
            last = now
        }
        let end = ProcessMeter.read()
        let updates = book.tally.withLock { $0.displayUpdates }
        let quotaUnits = quota.dailyLimit - quota.remaining()

        let giveUpAt = clock.monotonicMs() + max(30_000, 2 * slowReaderMs)
        while book.tally.withLock({ $0.delivered < total || $0.slowSupport < load.totalSupport }), clock.monotonicMs() < giveUpAt {
            try await clock.sleep(ms: 50)
        }
        // 余分に届くものが無いかを見るために、もう1回開き直すまで待つ。
        try await clock.sleep(ms: Int64(load.reopenEverySeconds + 1) * 1_000)

        let duplicates = hub.state.value.duplicates
        let skipped = hub.display.value.skippedTexts
        return book.tally.withLock { tally in
            var from = 0
            let phases = load.phases.map { phase in
                let count = phase.seconds * phase.eventsPerSecond
                defer { from += count }
                return ChatLoadResult.Phase(eventsPerSecond: phase.eventsPerSecond, seconds: phase.seconds, events: count, delay: .init(tally.delays[from..<from + count]))
            }
            return ChatLoadResult(
                name: load.name, transport: usesURLSession ? "URLSession（アプリと同じ部品）" : "最小の読み口（URLSession を除いた負荷を見るため）", sent: total, delivered: tally.delivered, missing: tally.seen.count { !$0 }, deliveredTwice: tally.twice,
                supportSent: load.totalSupport, supportDelivered: tally.support, duplicatesRemoved: duplicates,
                delay: .init(tally.delays[...]), phases: phases, seconds: end.at - first.at, cpuSeconds: end.cpuSeconds - first.cpuSeconds,
                displayUpdatesPerSecond: Double(updates) / Double(load.totalSeconds), displayedMax: tally.displayedMax, skippedTexts: skipped,
                slowReaderMs: slowReaderMs, slowSupport: tally.slowSupport, slowMissedTexts: tally.slowMissedTexts,
                quotaUnits: quotaUnits, samples: samples
            )
        }
    }

    private func readers(of hub: DefaultChatHub, _ book: Book, _ clock: SystemLiveClock) -> [Task<Void, Never>] {
        let (all, alerts, slow, display) = (
            hub.batches(subscriber: "recorder"), hub.batches(subscriber: "alert"), hub.batches(subscriber: "slow"), hub.display
        )
        let slowReaderMs = slowReaderMs
        return [
            Task {
                for await batch in all {
                    let nowMs = clock.epochMs()
                    book.tally.withLock { tally in
                        for event in batch.events {
                            guard let n = ChatLoad.number(event.id), tally.seen.indices.contains(n) else { continue }
                            if tally.seen[n] {
                                tally.twice += 1
                            } else {
                                tally.seen[n] = true
                                tally.delivered += 1
                                tally.delays[n] = Int32(clamping: nowMs - event.publishedAtMs)
                            }
                        }
                    }
                }
            },
            Task {
                for await batch in alerts {
                    let support = batch.events.count { $0.isSupport }
                    book.tally.withLock { $0.support += support }
                }
            },
            Task {
                // 渡し待ちの上限を超えて、普通のコメントだけが捨てられるはず。
                for await batch in slow {
                    let support = batch.events.count { $0.isSupport }
                    book.tally.withLock { tally in
                        tally.slowSupport += support
                        tally.slowMissedTexts += batch.missedTexts
                    }
                    guard (try? await clock.sleep(ms: slowReaderMs)) != nil else { return }
                }
            },
            Task {
                for await shown in display.values() {
                    book.tally.withLock { tally in
                        tally.displayUpdates += 1
                        tally.displayedMax = max(tally.displayedMax, shown.events.count)
                    }
                }
            },
        ]
    }
}

private struct NoQuotaStore: QuotaStore {
    func load() -> QuotaUsage? { nil }
    func save(_ usage: QuotaUsage) {}
}

public struct ChatLoadResult: Sendable {
    /// 投稿の時刻から、受け手が読むまで（ミリ秒）。
    public struct Delay: Sendable {
        public let p50: Int
        public let p95: Int
        public let p99: Int
        public let max: Int

        init(_ values: ArraySlice<Int32>) {
            let sorted = values.sorted()
            func at(_ percent: Int) -> Int {
                sorted.isEmpty ? 0 : Int(sorted[Swift.min(Swift.max((sorted.count * percent + 99) / 100 - 1, 0), sorted.count - 1)])
            }
            (p50, p95, p99, max) = (at(50), at(95), at(99), at(100))
        }
    }

    public struct Phase: Sendable {
        public let eventsPerSecond: Int
        public let seconds: Int
        public let events: Int
        public let delay: Delay
    }

    /// ある時点の、測る側のプロセスの姿。
    public struct Sample: Sendable {
        public let atSec: Int
        public let eventsPerSecond: Int
        public let received: Int
        public let rssMb: Double
        /// 直前の測定からの、1コアに対する割合。
        public let cpuPercent: Double
        public let lagMs: Int64
    }

    public let name: String
    public let transport: String
    public let sent: Int
    public let delivered: Int
    public let missing: Int
    public let deliveredTwice: Int
    public let supportSent: Int
    public let supportDelivered: Int
    /// 再び届いて、窓口が除いた件数。
    public let duplicatesRemoved: Int64
    public let delay: Delay
    public let phases: [Phase]
    public let seconds: Double
    public let cpuSeconds: Double
    public let displayUpdatesPerSecond: Double
    public let displayedMax: Int
    public let skippedTexts: Int64
    public let slowReaderMs: Int64
    public let slowSupport: Int
    public let slowMissedTexts: Int64
    public let quotaUnits: Int
    public let samples: [Sample]

    /// 仕様6章の合格の条件に合わないところ。空なら合格。
    public var failures: [String] {
        var out: [String] = []
        func check(_ ok: Bool, _ text: String) { if !ok { out.append(text) } }
        check(missing == 0, "取りこぼし \(missing) 件")
        check(deliveredTwice == 0, "重複 \(deliveredTwice) 件")
        check(supportDelivered == supportSent, "投げ銭 \(supportDelivered) / \(supportSent) 件")
        check(slowSupport == supportSent, "遅い受け手の投げ銭 \(slowSupport) / \(supportSent) 件")
        check(delay.p95 <= 1_000, "遅れの95パーセンタイル \(delay.p95) ms")
        check(displayUpdatesPerSecond <= 4.05, "画面の更新 毎秒 \(displayUpdatesPerSecond) 回")
        if let growth = rssGrowthMbPerMinute { check(growth <= 0.5, "メモリが毎分 \(growth) MB 増え続けた") }
        return out
    }

    /// いちばん多い区間の後半の、RSS の傾き（最小二乗）。前半は、重複の記憶（5万件）が埋まるまで増えるので見ない。
    /// 埋まりきる前に終わる短い回では、増え続けているのと見分けられないので nil。
    public var rssGrowthMbPerMinute: Double? {
        let peak = samples.map(\.eventsPerSecond).max() ?? 0
        guard phases.contains(where: { $0.eventsPerSecond == peak && $0.events >= 4 * ChatHubConfig().dedupeWindow }) else { return nil }
        let busy = samples.filter { $0.eventsPerSecond == peak }
        let steady = busy.dropFirst(busy.count / 2)
        guard steady.count >= 3 else { return nil }
        let x = steady.map { Double($0.atSec) / 60 }
        let y = steady.map(\.rssMb)
        let (mx, my) = (x.reduce(0, +) / Double(x.count), y.reduce(0, +) / Double(y.count))
        return zip(x, y).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / x.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }
    }

    /// `docs/results/chat-load-swift.md` に貼れる表。
    public var markdown: String {
        func f(_ value: Double) -> String { String(format: "%.2f", value) }
        func n(_ value: some BinaryInteger) -> String {
            let digits = Array(String(value))
            return digits.enumerated().map { i, c in i > 0 && (digits.count - i) % 3 == 0 ? ",\(c)" : "\(c)" }.joined()
        }
        var lines = ["### \(name)", "", "| 項目 | 値 |", "|---|---|"]
        lines += [
            ("判定", failures.isEmpty ? "合格" : "不合格（\(failures.joined(separator: "、"))）"),
            ("HTTP の部品", transport),
            ("送った件数 / 届いた件数", "\(n(sent)) / \(n(delivered))"),
            ("取りこぼし", "\(missing)"),
            ("受け手に二度渡った件数", "\(deliveredTwice)（再び届いて除いた分 \(n(duplicatesRemoved))）"),
            ("投げ銭 送った / 届いた", "\(n(supportSent)) / \(n(supportDelivered))"),
            ("遅れ p50 / p95 / p99 / 最大", "\(delay.p50) / \(delay.p95) / \(delay.p99) / \(delay.max) ms"),
            ("CPU 時間", "\(f(cpuSeconds)) 秒 / \(f(seconds)) 秒（1コアの \(f(cpuSeconds / seconds * 100))%・1件 \(f(cpuSeconds * 1e6 / Double(sent))) マイクロ秒）"),
            ("メモリ（RSS）の傾き（最多の区間の後半）", rssGrowthMbPerMinute.map { "毎分 \(f($0)) MB" } ?? "短い回なので測らない"),
            ("画面の更新", "毎秒 \(f(displayUpdatesPerSecond)) 回（一覧は最大 \(n(displayedMax)) 件・間引いた普通のコメント \(n(skippedTexts)) 件）"),
            ("\(slowReaderMs / 1_000)秒に1回しか読まない受け手", "投げ銭 \(n(slowSupport)) 件。捨てた普通のコメント \(n(slowMissedTexts)) 件"),
            ("使った割り当て", "\(n(quotaUnits)) 単位"),
        ].map { "| \($0.0) | \($0.1) |" }
        lines += ["", "| 毎秒の件数 | 秒 | 件数 | p50 | p95 | p99 | 最大（ms） |", "|---:|---:|---:|---:|---:|---:|---:|"]
        lines += phases.map {
            "| \(n($0.eventsPerSecond)) | \($0.seconds) | \(n($0.events)) | \($0.delay.p50) | \($0.delay.p95) | \($0.delay.p99) | \($0.delay.max) |"
        }
        lines += ["", "| 経過（秒） | 毎秒の件数 | 届いた累計 | RSS（MB） | CPU（1コア比） | 窓口から受け手までの最大（遅い受け手を含む。ms） |", "|---:|---:|---:|---:|---:|---:|"]
        lines += samples.map { "| \($0.atSec) | \(n($0.eventsPerSecond)) | \(n($0.received)) | \(f($0.rssMb)) | \(f($0.cpuPercent))% | \($0.lagMs) |" }
        return lines.joined(separator: "\n") + "\n"
    }
}

enum ProcessMeter {
    struct Reading {
        let at: Double
        let cpuSeconds: Double
    }

    static func read() -> Reading {
        var usage = rusage()
        // 0 は RUSAGE_SELF。OS によって定数の型が違うので、数で書く。
        getrusage(0, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
        return Reading(at: ProcessInfo.processInfo.systemUptime, cpuSeconds: seconds(usage.ru_utime) + seconds(usage.ru_stime))
    }

    /// 使っている最中のメモリ。抱えている空きを含まないので、時計を速めた長い流しでも、増え続けているかがそのまま見える。Linux でだけ測れる。
    static func usedMb() -> Double {
        #if canImport(Glibc)
        // `malloc_info` の終わりに全体の合計が並ぶ。OS から借りた分から空きを引き、大きな塊（mmap）を足す。
        guard let symbol = dlsym(nil, "malloc_info") else { return 0 }
        var text: UnsafeMutablePointer<CChar>?
        var length = 0
        guard let file = open_memstream(&text, &length) else { return 0 }
        _ = unsafeBitCast(symbol, to: (@convention(c) (Int32, UnsafeMutablePointer<FILE>) -> Int32).self)(0, file)
        fclose(file)
        defer { free(text) }
        guard let text else { return 0 }
        let lines = String(cString: text).split(separator: "\n")
        func size(_ prefix: String) -> Int {
            guard let line = lines.last(where: { $0.hasPrefix(prefix) }), let start = line.range(of: "size=\"") else { return 0 }
            return Int(line[start.upperBound...].prefix(while: \.isNumber)) ?? 0
        }
        let used = size("<system type=\"current\"") - size("<total type=\"fast\"") - size("<total type=\"rest\"") + size("<total type=\"mmap\"")
        return Double(used) / 1_048_576
        #else
        return 0
        #endif
    }

    /// 空いたまま抱えている分を OS に返してから測る（増え続けているかを見分けるため）。Linux でだけ測れる。
    static func rssMb() -> Double {
        #if canImport(Glibc)
        if let symbol = dlsym(nil, "malloc_trim") {
            _ = unsafeBitCast(symbol, to: (@convention(c) (Int) -> Int32).self)(0)
        }
        #endif
        guard let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8),
              let line = status.split(separator: "\n").first(where: { $0.hasPrefix("VmRSS") })
        else { return 0 }
        return (Double(line.filter(\.isNumber)) ?? 0) / 1_024
    }
}
