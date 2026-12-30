import LiveCore
import Synchronization

/// 迷惑かもしれないコメントを挙げる（F-10「スパムの整理」）。挙げるだけで、消すのも追放するのも配信者が決める。
/// 配信中だけメモリに持つ。
final class SpamWatch: Sendable {
    /// 荒らしが続いても、手で見られる数に収める。
    private static let max = 200

    private let detector = Mutex(SpamDetector())
    private let list = StateSource<[SpamSuspect]>([])
    private let hidden = Mutex<Set<String>>([])

    /// 新しい順。
    var suspects: StateValue<[SpamSuspect]> { list.state }

    /// 隠している人（F-10）の分は挙げない。
    func hide(_ channelIds: Set<String>) {
        detector.withLock { _ in
            hidden.withLock { $0 = channelIds }
            if !channelIds.isEmpty { list.send(list.value.filter { !channelIds.contains($0.event.author.channelId) }) }
        }
    }

    /// 届いた順に、1つの受け手から渡す。
    func accept(_ batch: ChatBatch) {
        detector.withLock { detector in
            var found: [SpamSuspect] = []
            var gone: Set<String> = []
            var banned: Set<String> = []
            for event in batch.events {
                switch event {
                case .text(let text): if let suspect = detector.check(text) { found.append(suspect) }
                case .deleted(let deleted): gone.insert(deleted.id)
                case .userBanned(let ban): banned.insert(ban.bannedChannelId)
                default: break
                }
            }
            if found.isEmpty && gone.isEmpty && banned.isEmpty { return }
            let away = banned.union(hidden.withLock { $0 })
            let all = (found.reversed() + list.value).filter {
                !gone.contains($0.event.id) && !away.contains($0.event.author.channelId)
            }
            list.send(Array(all.prefix(Self.max)))
        }
    }

    func dismiss(_ id: String) {
        detector.withLock { _ in list.send(list.value.filter { $0.event.id != id }) }
    }

    func clear() {
        detector.withLock { detector in
            detector = SpamDetector()
            list.send([])
        }
    }
}

/// 書き込みを止めている人。`untilEpochMs` が nil なら解除するまで。
public struct Restriction: Equatable, Sendable, Identifiable {
    public let author: ChatAuthor
    public let banId: String
    public let untilEpochMs: Int64?

    public var id: String { banId }
}

/// コメントの送信と、投稿者の管理（F-10）。止めた人の一覧は配信のあいだだけメモリに持ち、保存しない（仕様8章）。
public final class Moderation: Sendable {
    private let api: any LiveApi
    private let hub: any ChatHub
    private let clock: any LiveClock
    private let lock = Mutex(())
    private let list = StateSource<[Restriction]>([])

    public var restrictions: StateValue<[Restriction]> { list.state }

    init(api: any LiveApi, hub: any ChatHub, clock: any LiveClock) {
        self.api = api
        self.hub = hub
        self.clock = clock
    }

    /// どれも、できたら true。
    func send(_ text: String, to chatId: String) async -> Bool {
        await attempt { try await self.api.sendChat(liveChatId: chatId, text: text) }
    }

    func delete(_ event: ChatEvent) async -> Bool {
        await attempt {
            try await self.api.deleteChat(messageId: event.id)
            self.hub.removeLocally(eventId: event.id)
        }
    }

    func restrict(_ author: ChatAuthor, in chatId: String, durationSec: Int64?) async -> Bool {
        await attempt {
            let id = try await self.api.ban(liveChatId: chatId, channelId: author.channelId, durationSec: durationSec)
            // これより後のコメントは YouTube が止める。取得の側で人ごと隠すと、解除したあとも読めなくなるので、いま出ている分だけを消す。
            for event in self.hub.display.value.events where event.author?.channelId == author.channelId {
                self.hub.removeLocally(eventId: event.id)
            }
            let until = durationSec.map { self.clock.epochMs() + $0 * 1_000 }
            self.change { all in
                [Restriction(author: author, banId: id, untilEpochMs: until)] + all.filter { $0.author.channelId != author.channelId }
            }
        }
    }

    func release(_ restriction: Restriction) async -> Bool {
        await attempt {
            try await self.api.unban(banId: restriction.banId)
            self.change { $0.filter { $0 != restriction } }
        }
    }

    /// 時間の過ぎた一時停止を一覧から外す。
    public func dropExpired() {
        let now = clock.epochMs()
        change { $0.filter { $0.untilEpochMs.map { $0 > now } ?? true } }
    }

    func clear() { change { _ in [] } }

    private func change(_ change: ([Restriction]) -> [Restriction]) {
        lock.withLock { _ in list.send(change(list.value)) }
    }

    private func attempt(_ action: @Sendable () async throws -> Void) async -> Bool {
        do {
            try await action()
            return true
        } catch {
            return false
        }
    }
}
