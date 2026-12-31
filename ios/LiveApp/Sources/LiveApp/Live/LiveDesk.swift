import Foundation
import LiveCore
import Observation

/// 配信中の画面の、3つの表示。並びは、横に引いたときの並び。変わるのは手元だけで、視聴者に届く映像には関わらない。
public enum LiveView: Int, CaseIterable, Sendable {
    case comments
    case both
    case video

    /// 指を右へ引くと左の表示が、左へ引くと右の表示が出る。端では nil。
    public func neighbor(draggedRight: Bool) -> LiveView? { LiveView(rawValue: rawValue + (draggedRight ? -1 : 1)) }

    /// 指を離したとき、隣の表示に決めるか。`moved` は指の向きへ進んだ長さ、`speed` は同じ向きの速さ（毎秒）。
    public static func turns(moved: Double, width: Double, speed: Double) -> Bool {
        // 引き戻しながら離したときは、進んでいても戻す。
        if speed <= -flick { return false }
        return moved >= width * commit || (moved > 0 && speed >= flick)
    }

    private static let commit = 0.28
    private static let flick = 600.0
}

/// 一覧の絞り込み。
public enum CommentFilter: CaseIterable, Sendable {
    case all
    case money
    case members
    case suspects

    public var label: String {
        switch self {
        case .all: "すべて"
        case .money: "投げ銭"
        case .members: "メンバー"
        case .suspects: "迷惑かも"
        }
    }

    /// `money` と `suspects` は、別の形で並べる。
    public func keeps(_ event: ChatEvent) -> Bool {
        guard self == .members else { return true }
        return switch event {
        case .newMember, .memberMilestone, .membershipGift, .membershipGiftReceived: true
        default: event.author?.isMember == true
        }
    }
}

/// お礼を言った投げ銭・加入の控え。`chatId` の配信のあいだだけ残す。名前も本文も持たない。
public struct Thanked: Codable, Equatable, Sendable {
    public var chatId: String?
    public var ids: Set<String> = []

    public init(chatId: String? = nil, ids: Set<String> = []) {
        self.chatId = chatId
        self.ids = ids
    }
}

extension ChatEvent {
    /// 贈った人にお礼を言う物か。贈られて受け取っただけの人は数えない。
    public var owesThanks: Bool {
        if case .membershipGiftReceived = self { false } else { isSupport }
    }
}

/// お礼の要る物を、済んだ物と分けた一覧。
public struct Gifts: Equatable, Sendable {
    /// お礼がまだの物。古い順。
    public let owed: [ChatEvent]
    /// お礼を言った物。新しい順。
    public let thanked: [ChatEvent]
    /// まだお礼を言っていない、いちばん新しく届いた物。
    public let latest: ChatEvent?

    public init(_ events: [ChatEvent], done: Set<String>) {
        // ギフトの連打は、同じ ID のまま回数だけ増えて届く。最後の1つだけを残す。
        var place: [String: Int] = [:]
        var all: [ChatEvent] = []
        for event in events where event.owesThanks {
            if let index = place[event.id] {
                all[index] = event
            } else {
                place[event.id] = all.count
                all.append(event)
            }
        }
        owed = all.filter { !done.contains($0.id) }
        thanked = all.filter { done.contains($0.id) }.reversed()
        latest = all.last.flatMap { done.contains($0.id) ? nil : $0 }
    }
}

/// 配信中の画面が覚えておくこと。ほかの画面へ行って戻っても、選んだままにする。
@MainActor @Observable
public final class LiveDesk {
    /// 選ぶまでは nil。前の配信の「両方」か「映像」から始める。
    var chosen: LiveView?
    public var filter = CommentFilter.all
    /// いま届いた物。操作が引っこんでいても、しばらく札を出す。
    public private(set) var fresh: String?
    /// 額の大きい札を、広げて出しているあいだの物。
    public private(set) var unfolded: String?
    /// お礼を言った直後の物。間違えて押しても戻せる。
    public internal(set) var undoable: ChatEvent?

    @ObservationIgnored private let clock: any LiveClock
    /// もう知っている物。配信を続け直したときに、前の分を新しく届いたことにしない。
    @ObservationIgnored private var known: Set<String> = []
    @ObservationIgnored private var showing: Task<Void, Never>?
    @ObservationIgnored private var undoing: Task<Void, Never>?

    init(clock: any LiveClock) { self.clock = clock }

    /// 一覧が変わった。新しく増えた投げ銭・加入があれば、札を出す。
    func received(_ events: [ChatEvent]) {
        let owed = events.filter(\.owesThanks)
        let news = owed.last { !known.contains($0.dedupeKey) }
        known = Set(owed.map(\.dedupeKey))
        guard let news, clock.epochMs() - news.publishedAtMs < Self.recentMs else { return }
        showing?.cancel()
        fresh = news.id
        unfolded = news.id
        showing = Task { [clock] in
            guard (try? await clock.sleep(ms: Self.unfoldedMs)) != nil else { return }
            unfolded = nil
            guard (try? await clock.sleep(ms: Self.freshMs - Self.unfoldedMs)) != nil else { return }
            fresh = nil
        }
    }

    func thanked(_ event: ChatEvent?) {
        undoing?.cancel()
        undoable = event
        guard event != nil else { return }
        undoing = Task { [clock] in
            guard (try? await clock.sleep(ms: Self.undoMs)) != nil else { return }
            undoable = nil
        }
    }

    func reset() {
        chosen = nil
        filter = .all
        showing?.cancel()
        fresh = nil
        unfolded = nil
        thanked(nil)
    }

    private static let unfoldedMs: Int64 = 5_000
    private static let freshMs: Int64 = 8_000
    private static let undoMs: Int64 = 5_000
    private static let recentMs: Int64 = 60_000
}

/// 倍率の窓。1つの倍率に1マスを使い、となりの倍率までを比で進む。
public struct ZoomWindow: Equatable, Sendable {
    public let steps: [Float]

    public init(steps: [Float]) { self.steps = steps }

    /// `zoom` が、何マス目にあるか。
    public func place(of zoom: Float) -> Float {
        guard let first = steps.first, zoom > first else { return 0 }
        for (index, step) in steps.enumerated().dropLast() where zoom < steps[index + 1] {
            return Float(index) + log2(zoom / step) / log2(steps[index + 1] / step)
        }
        return Float(steps.count - 1)
    }

    /// 並んでいる倍率の近くでは、ちょうどに合わせる。
    public func zoom(at place: Float) -> Float {
        guard let last = steps.indices.last else { return 1 }
        let kept = min(max(place, 0), Float(last))
        let near = kept.rounded()
        if abs(kept - near) < 0.06 { return steps[Int(near)] }
        let index = Int(kept)
        return steps[index] * exp2((kept - Float(index)) * log2(steps[index + 1] / steps[index]))
    }
}

/// 電池が残り少ないときの知らせの段。充電しているあいだは出さない。
public func batteryAlert(_ device: DeviceState) -> Int? {
    guard device.charging != true, let percent = device.batteryPercent else { return nil }
    return percent <= 10 ? 10 : percent <= 20 ? 20 : nil
}
