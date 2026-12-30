import Foundation
import LiveCore
import Synchronization

/// 24時間ぶんのコメント（毎秒50件・432万件）を、時計だけを速めて流す（仕様6章「増え続けない」）。
/// 割り当ての間隔は `QuotaTests` で見るので、ここでは入れない。Kotlin の `ChatDayTest` と同じ流し方。
public struct ChatDayRun: Sendable {
    public struct Hour: Sendable {
        public let hour: Int
        public let received: Int64
        /// 使っている最中のメモリ。RSS は確保と解放のくせで揺れるので、増え続けていないかはこちらで見る。
        public let usedMb: Double
        public let rssMb: Double
    }

    public struct Result: Sendable {
        public let sent: Int64
        public let received: Int64
        public let support: Int64
        public let largestDisplay: Int
        public let insights: SessionInsights
        public let hours: [Hour]

        /// 後ろの半分での、使っているメモリの傾き（最小二乗）。前の半分は、重複の記憶が埋まるまで増えるので見ない。
        public var growthMbPerHour: Double {
            let steady = hours.dropFirst(hours.count / 2)
            let count = Double(steady.count)
            let x = steady.map { Double($0.hour) }
            let y = steady.map(\.usedMb)
            let (meanX, meanY) = (x.reduce(0, +) / count, y.reduce(0, +) / count)
            let spread = x.map { ($0 - meanX) * ($0 - meanX) }.reduce(0, +)
            return spread == 0 ? 0 : zip(x, y).map { ($0 - meanX) * ($1 - meanY) }.reduce(0, +) / spread
        }
    }

    private let hours: Int
    private let minutesPerHour: Int

    /// `minutesPerHour` を減らすと、毎回の試験で走らせる短い版になる。
    public init(hours: Int = 24, minutesPerHour: Int = 60) {
        self.hours = hours
        self.minutesPerHour = minutesPerHour
    }

    public func run(onHour: (Hour) -> Void = { _ in }) -> Result {
        let time = VirtualTime()
        let start = time.epochMs()
        let source = DaySource(time: time, startEpochMs: start)
        let hub = DefaultChatHub(
            clock: time, quota: EndlessLedger(resetsAt: start + 7 * 24 * 3_600_000), stream: source,
            poll: ScriptedChatSource(.poll, time: time, script: []),
            config: ChatHubConfig(), pacer: QuotaPacer(), jitter: { $0 / 2 }, executor: time
        )
        let seen = Mutex(Seen(insights: InsightsRecorder(startedAtEpochMs: start)))
        let batches = hub.batches(subscriber: "insights")
        let reader = time.launch {
            for await batch in batches {
                seen.withLock { seen in
                    seen.received += Int64(batch.events.count)
                    seen.support += Int64(batch.events.count(where: \.isSupport))
                    seen.insights.accept(batch.events, nowEpochMs: time.epochMs())
                }
            }
        }
        time.runCurrent()
        hub.start(liveChatId: "chat")
        var measured: [Hour] = []
        var largest = 0
        for hour in 1...hours {
            for _ in 0..<minutesPerHour {
                time.advance(ms: 60_000)
                largest = max(largest, hub.display.value.events.count)
            }
            seen.withLock { $0.insights.statistics(atEpochMs: time.epochMs(), viewers: Int64(100 * hour), likes: Int64(hour)) }
            let now = Hour(hour: hour, received: seen.withLock { $0.received }, usedMb: ProcessMeter.usedMb(), rssMb: ProcessMeter.rssMb())
            measured.append(now)
            onHour(now)
        }
        hub.stop()
        reader.cancel()
        time.runCurrent()
        return seen.withLock {
            Result(sent: source.sent, received: $0.received, support: $0.support, largestDisplay: largest, insights: $0.insights.snapshot(), hours: measured)
        }
    }

    private struct Seen {
        var received: Int64 = 0
        var support: Int64 = 0
        var insights: InsightsRecorder
    }
}

/// 減らない割り当て。
private final class EndlessLedger: QuotaLedger {
    let dailyLimit = 1_000_000_000
    private let resetsAt: Int64

    init(resetsAt: Int64) {
        self.resetsAt = resetsAt
    }

    func record(_ method: ApiMethod) {}
    func remaining() -> Int { dailyLimit }
    func resetsAtEpochMs() -> Int64 { resetsAt }
    func markExhausted() {}
}

/// 毎秒50件。約10秒で閉じ、開き直すと直前の75件をもう一度送る。100件に1件は投げ銭か加入。
private final class DaySource: ChatSource {
    let kind = ChatSourceKind.stream
    private let time: VirtualTime
    private let startEpochMs: Int64
    private let count = Mutex<Int64>(0)

    var sent: Int64 { count.withLock { $0 } }

    init(time: VirtualTime, startEpochMs: Int64) {
        self.time = time
        self.startEpochMs = startEpochMs
    }

    func open(liveChatId: String, pageToken: String?) -> AsyncThrowingStream<ChatPage, any Error> {
        AsyncThrowingStream { output in
            let work = Task(executorPreference: time) { [self] in
                let before = sent
                output.yield(page(max(0, before - 75)..<before))
                for _ in 0..<10 {
                    do { try await time.sleep(ms: 1_000) } catch { return output.finish() }
                    let from = count.withLock { count in
                        count += 50
                        return count - 50
                    }
                    output.yield(page(from..<(from + 50)))
                }
                output.finish()
            }
            output.onTermination = { _ in work.cancel() }
        }
    }

    private func page(_ numbers: Range<Int64>) -> ChatPage {
        ChatPage(events: numbers.map(event), nextPageToken: "\(numbers.upperBound)", pollingIntervalMs: nil)
    }

    private func event(_ number: Int64) -> ChatEvent {
        let id = "e\(number)"
        let author = ChatAuthor(channelId: "UC-u\(number % 5_000)", displayName: "見本\(number % 5_000)")
        // 開始からの時刻は番号で決まるので、送り直しても同じになる。
        let atMs = min(startEpochMs + (number / 50 + 1) * 1_000, time.epochMs())
        if number % 100 != 0 { return .text(.init(id: id, publishedAtMs: atMs, author: author, text: "見本の文 \(number)")) }
        if number % 1_000 == 0 { return .newMember(.init(id: id, publishedAtMs: atMs, author: author, level: "応援")) }
        return .superChat(.init(id: id, publishedAtMs: atMs, author: author, amount: ChatAmount(micros: 500_000_000, currency: "JPY", display: "¥500"), tier: 3))
    }
}
