import Foundation
import LiveCore
import Synchronization

/// コメントの負荷の形（`testdata/load/`）。
public struct ChatLoad: Codable, Sendable {
    public struct Phase: Codable, Sendable {
        public let seconds: Int
        public let eventsPerSecond: Int
    }

    public let name: String
    public let phases: [Phase]
    /// 何件に1件を投げ銭にするか。
    public let supportEvery: Int
    public let reopenEverySeconds: Int
    /// 開き直したときに再び届く件数。
    public let redeliverOnReopen: Int

    private static let viewers = 10_000

    /// 本物の ID はもっと長い。重複を覚えるメモリを小さく見積もらないように、長さをそろえる。
    private static let idLength = 80

    /// 読めても、割り算や範囲が作れない形なら投げる。
    public static func read(_ data: Data) throws -> ChatLoad {
        let load = try TestData.decodeStrictly(ChatLoad.self, from: data)
        let valid = !load.phases.isEmpty && load.phases.allSatisfy { $0.seconds > 0 && (1...1_000).contains($0.eventsPerSecond) }
            && load.supportEvery > 0 && load.reopenEverySeconds > 0 && load.redeliverOnReopen >= 0
        if !valid { throw ContractError("負荷の形が正しくない") }
        return load
    }

    public var totalSeconds: Int { phases.reduce(0) { $0 + $1.seconds } }
    public var totalEvents: Int { phases.reduce(0) { $0 + $1.seconds * $1.eventsPerSecond } }
    public var totalSupport: Int { totalEvents / supportEvery }

    package func isSupport(_ n: Int) -> Bool { (n + 1) % supportEvery == 0 }

    /// `n` 番目を投稿する時刻。最初の投稿から何ミリ秒後か。
    package func offsetMs(_ n: Int) -> Int64 {
        var (rest, seconds) = (n, 0)
        for phase in phases {
            let count = phase.seconds * phase.eventsPerSecond
            if rest < count {
                return Int64(seconds + rest / phase.eventsPerSecond) * 1_000 + Int64(rest % phase.eventsPerSecond * 1_000 / phase.eventsPerSecond)
            }
            rest -= count
            seconds += phase.seconds
        }
        return Int64(seconds) * 1_000
    }

    package static func number(_ id: String) -> Int? {
        let parts = id.split(separator: "-", maxSplits: 2)
        return parts.count == 3 && parts[0] == "load" ? Int(parts[1]) : nil
    }

    /// `liveChatMessage` 1件の JSON。欄は本物の応答と同じものを入れる（読む手間を小さく見積もらないように）。
    /// 乱数を使わないので、何度回しても、どちらの OS でも、同じ番号に同じ種類が当たる。
    func item(_ n: Int, startMs: Int64) -> String {
        let id = "load-\(n)-".padding(toLength: Self.idLength, withPad: "x", startingAt: 0)
        let viewer = n % Self.viewers
        let atMs = startMs + offsetMs(n)
        let millis = String(atMs % 1_000 + 1_000).dropFirst()
        let at = Date(timeIntervalSince1970: Double(atMs / 1_000)).ISO8601Format().dropLast() + ".\(millis)Z"
        let content = isSupport(n)
            ? #""type":"superChatEvent","superChatDetails":{"amountMicros":"500000000","currency":"JPY","amountDisplayString":"¥500","userComment":"投げ銭 \#(n)","tier":3}"#
            : #""type":"textMessageEvent","textMessageDetails":{"messageText":"コメント \#(n)"}"#
        return #"{"kind":"youtube#liveChatMessage","etag":"e","id":"\#(id)","snippet":{"liveChatId":"load","authorChannelId":"UC-load-\#(viewer)","#
            + #""publishedAt":"\#(at)","hasDisplayContent":true,"displayMessage":"コメント \#(n)",\#(content)},"#
            + #""authorDetails":{"channelId":"UC-load-\#(viewer)","channelUrl":"http://www.youtube.com/channel/UC-load-\#(viewer)","#
            + #""displayName":"視聴者\#(viewer)","profileImageUrl":"https://example.invalid/\#(viewer).png","#
            + #""isVerified":false,"isChatOwner":false,"isChatSponsor":false,"isChatModerator":false}}"#
    }
}

/// 負荷を出す側。この端末の中だけの擬似の streamList。
///
/// コメントは、決めた投稿時刻が来てから出す。出す側が遅れても投稿時刻は動かさないので、遅れは測る側の数字に全部出る。
package final class ChatLoadServer: Sendable {
    package static let liveChatId = "load"

    private let server: LoopbackServer
    private let startedAtMs: StartTime
    package var origin: String { server.origin }

    private final class StartTime: Sendable {
        let value = Mutex<Int64?>(nil)
    }

    package init(_ load: ChatLoad) throws {
        let start = StartTime()
        startedAtMs = start
        let total = load.totalEvents
        server = try LoopbackServer { request, response in
            guard request.path == "/youtube/v3/liveChat/messages/stream", request.query["liveChatId"] == Self.liveChatId else {
                return try response.reply(404, "")
            }
            let pageSize = Int(request.query["maxResults"] ?? "") ?? 500
            // 続きの位置は「次に送る番号」。開き直しでは、少し前から送り直す。
            var next = max((Int(request.query["pageToken"] ?? "") ?? 0) - load.redeliverOnReopen, 0)
            let closesAt = ContinuousClock.now + .seconds(load.reopenEverySeconds)
            try response.head(200, headers: ["Content-Type": "application/json; charset=UTF-8"])
            var first = true
            while ContinuousClock.now < closesAt {
                var items: [String] = []
                if let startMs = start.value.withLock({ $0 }) {
                    let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
                    while next < total, items.count < pageSize, startMs + load.offsetMs(next) <= nowMs {
                        items.append(load.item(next, startMs: startMs))
                        next += 1
                    }
                }
                if !items.isEmpty || first {
                    let page = #"{"kind":"youtube#liveChatMessageListResponse","nextPageToken":"\#(next)","items":[\#(items.joined(separator: ","))]}"#
                    try response.send(Data(((first ? "[" : ",\n") + page).utf8))
                    first = false
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
            try response.send(Data("]".utf8))
            try response.end()
        }
    }

    /// 最初の投稿の時刻（壁時計のミリ秒）を決める。
    package func start(atMs: Int64) { startedAtMs.value.withLock { $0 = atMs } }
}
