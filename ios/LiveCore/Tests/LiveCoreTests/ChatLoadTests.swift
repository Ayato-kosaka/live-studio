import Foundation
import LiveCoreTesting
import Testing

@testable import LiveCore

@Suite("コメントの負荷")
struct ChatLoadTests {
    @Test func 負荷の形が仕様6章に合い_番号ごとの中身が決まっている() throws {
        let file = TestData.root.appendingPathComponent("load/viewers-10k.json")
        let load = try ChatLoad.read(Data(contentsOf: file))
        #expect(load.phases.contains { $0.eventsPerSecond == 500 && $0.seconds == 600 })
        #expect(load.totalEvents == 306_000 && load.totalSupport == 3_060 && load.totalSeconds == 720)
        #expect((0..<load.totalEvents).count(where: load.isSupport) == load.totalSupport)
        #expect([0, 49, 50, 3_000, 305_999].map(load.offsetMs) == [0, 980, 1_000, 60_000, 719_980])
        #expect(throws: ContractError.self) { try ChatLoad.read(Data(#"{"name":"","phases":[],"supportEvery":1,"reopenEverySeconds":1,"redeliverOnReopen":0}"#.utf8)) }
    }

    /// 負荷試験の短い版。仕様の10分の版は `swift run -c release chat-load viewers-10k.json`。
    @Test func 毎秒500件でも_取りこぼさず_重ねない() async throws {
        // 8秒より短く閉じると、割り当てを守るための間隔が入り、遅れの試験にならない（本物は約10秒）。
        let load = try ChatLoad.read(Data("""
            {"name":"短い版","phases":[{"seconds":2,"eventsPerSecond":50},{"seconds":18,"eventsPerSecond":500}],
             "supportEvery":100,"reopenEverySeconds":8,"redeliverOnReopen":75}
            """.utf8))
        let server = try ChatLoadServer(load)
        let result = try await ChatLoadRun(load: load, sampleEverySeconds: 2, slowReaderMs: 5_000).run(origin: server.origin) { server.start(atMs: $0) }
        #expect(result.missing == 0 && result.deliveredTwice == 0 && result.delivered == 9_100)
        #expect(result.supportDelivered == 91 && result.slowSupport == 91)
        #expect(result.displayUpdatesPerSecond <= 4.05)
        #expect(result.duplicatesRemoved > 0, "重複を起こせていなければ、除けたことの証拠にならない")
        // 遅れの合否は、ほかの試験と並べて走らせるここでは決めない（機械の混み具合で変わる）。`chat-load` で決める。
        #expect(result.markdown.contains("| 送った件数 / 届いた件数 | 9,100 / 9,100 |"))
    }

    /// 24時間ぶんの流し方の短い版。全部は `swift run -c release chat-load --day`。
    @Test func 十分ぶんを時計を速めて流しても_取りこぼさず_一覧が上限を超えない() {
        let result = ChatDayRun(hours: 1, minutesPerHour: 10).run()
        #expect(result.sent >= 29_000)
        #expect((0...50).contains(result.sent - result.received))
        #expect(result.support >= result.received / 100)
        #expect(result.largestDisplay <= 4_000)
        #expect(result.insights.chat.reduce(0) { $0 + $1.value } == result.received)
    }
}
