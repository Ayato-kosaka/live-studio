import LiveCore

/// `support_event.kind`。
enum SupportKind: String {
    case superChat = "SUPER_CHAT"
    case superSticker = "SUPER_STICKER"
    case gift = "GIFT"
    case newMember = "NEW_MEMBER"
    /// メンバーの段の引き上げ。加入の人数には数えない。
    case memberUpgrade = "MEMBER_UPGRADE"
    case milestone = "MILESTONE"
    case membershipGift = "MEMBERSHIP_GIFT"
}

/// 投げ銭・加入の1件（`support_event` の1行）。
struct SupportRow: Equatable, Sendable {
    let id: String
    let sessionId: String
    let broadcastId: String
    let kind: SupportKind
    let publishedAtMs: Int64
    var authorChannelId: String?
    var authorName: String?
    var message: String?
    var amount: ChatAmount?
    var tier: Int?
    var itemName: String?
    var months: Int?
    var giftCount: Int?
    var jewels: Int?
    var comboCount: Int?
    var alerted = false
    var removedAtMs: Int64?

    init(id: String, sessionId: String, broadcastId: String, kind: SupportKind, publishedAtMs: Int64) {
        self.id = id
        self.sessionId = sessionId
        self.broadcastId = broadcastId
        self.kind = kind
        self.publishedAtMs = publishedAtMs
    }

    /// 1件1行にする出来事でなければ nil。贈られた側の1人ずつの知らせは、贈った側の人数と重なるので残さない。
    init?(_ event: ChatEvent, sessionId: String, broadcastId: String) {
        func row(_ kind: SupportKind) -> SupportRow {
            var row = SupportRow(id: event.id, sessionId: sessionId, broadcastId: broadcastId, kind: kind, publishedAtMs: event.publishedAtMs)
            row.authorChannelId = event.author?.channelId
            row.authorName = event.author?.displayName
            return row
        }
        switch event {
        case .superChat(let e):
            self = row(.superChat)
            (amount, tier, message) = (e.amount, e.tier, e.text)
        case .superSticker(let e):
            self = row(.superSticker)
            (amount, tier, itemName) = (e.amount, e.tier, e.altText)
        case .gift(let e):
            self = row(.gift)
            (itemName, jewels, comboCount) = (e.name, e.jewels, max(e.comboCount, 1))
        case .newMember(let e):
            self = row(e.isUpgrade ? .memberUpgrade : .newMember)
            itemName = e.level
        case .memberMilestone(let e):
            self = row(.milestone)
            (itemName, months, message) = (e.level, e.months, e.text)
        case .membershipGift(let e):
            self = row(.membershipGift)
            (itemName, giftCount) = (e.level, e.count)
        case .membershipGiftReceived, .text, .poll, .deleted, .userBanned, .notice: return nil
        }
    }

    mutating func remove(atMs: Int64) {
        guard removedAtMs == nil else { return }
        (authorChannelId, authorName, message) = (nil, nil, nil)
        removedAtMs = atMs
    }

    /// 画面と通知に渡す形。持っていない値（投稿者の絵など）は空のまま。
    var event: ChatEvent {
        let author = ChatAuthor(channelId: authorChannelId ?? "", displayName: authorName ?? "")
        let item = itemName ?? ""
        let amount = amount ?? ChatAmount(micros: 0, currency: "", display: "")
        return switch kind {
        case .superChat:
            .superChat(.init(id: id, publishedAtMs: publishedAtMs, author: author, amount: amount, tier: tier ?? 0, text: message ?? ""))
        case .superSticker:
            .superSticker(.init(id: id, publishedAtMs: publishedAtMs, author: author, amount: amount, tier: tier ?? 0, stickerId: "", altText: item))
        case .gift:
            .gift(.init(id: id, publishedAtMs: publishedAtMs, author: author, name: item, jewels: jewels ?? 0, comboCount: comboCount ?? 1))
        case .newMember, .memberUpgrade:
            .newMember(.init(id: id, publishedAtMs: publishedAtMs, author: author, level: item, isUpgrade: kind == .memberUpgrade))
        case .milestone:
            .memberMilestone(.init(id: id, publishedAtMs: publishedAtMs, author: author, level: item, months: months ?? 0, text: message ?? ""))
        case .membershipGift:
            .membershipGift(.init(id: id, publishedAtMs: publishedAtMs, author: author, level: item, count: giftCount ?? 0))
        }
    }
}

/// 1つの枠に届いた投げ銭の合計。続きから配信しても、枠の最初から数える。
public struct SupportTotals: Codable, Equatable, Sendable {
    /// 通貨ごと。通貨をまたいで足さない。件数の多い順。
    public var money: [MoneyTotal] = []
    public var newMembers = 0
    public var giftedMembers = 0
    public var jewels: Int64 = 0

    public init() {}
}

/// 1つの枠の投げ銭の帳面。配信中はこれが正で、変わった行だけをデータベースに書く。
///
/// 同じ番号は1行だけ。再び届いた分は、連打の数が増えたときのほかは何も変えない。
public struct SupportLedger: Sendable {
    public let sessionId: String
    public let broadcastId: String
    /// 届いた順（読み戻した分は、送られた順）。
    private var order: [String] = []
    private var rows: [String: SupportRow] = [:]
    private var unsaved: Set<String> = []

    public init(sessionId: String, broadcastId: String) {
        self.init(sessionId: sessionId, broadcastId: broadcastId, saved: [])
    }

    init(sessionId: String, broadcastId: String, saved: [SupportRow]) {
        self.sessionId = sessionId
        self.broadcastId = broadcastId
        order = saved.map(\.id)
        rows = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// まだ書いていない行がある。
    public var hasUnsaved: Bool { !unsaved.isEmpty }

    /// `ChatHub.batches` の束を、届いた順に渡す。
    public mutating func accept(_ events: [ChatEvent]) {
        for event in events {
            switch event {
            case .deleted(let deleted): remove(deleted.id, atMs: deleted.publishedAtMs)
            case .userBanned(let banned):
                for (id, row) in rows where row.authorChannelId == banned.bannedChannelId && row.publishedAtMs <= banned.publishedAtMs {
                    remove(id, atMs: banned.publishedAtMs)
                }
            default: add(event)
            }
        }
    }

    private mutating func add(_ event: ChatEvent) {
        guard let row = SupportRow(event, sessionId: sessionId, broadcastId: broadcastId) else { return }
        if let known = rows[row.id] {
            guard let count = row.comboCount, count > known.comboCount ?? 0 else { return }
            rows[row.id]?.comboCount = count
            // 増えた分は、まだ鳴らしていない。
            rows[row.id]?.alerted = false
        } else {
            order.append(row.id)
            rows[row.id] = row
        }
        unsaved.insert(row.id)
    }

    private mutating func remove(_ id: String, atMs: Int64) {
        guard rows[id] != nil, rows[id]?.removedAtMs == nil else { return }
        rows[id]?.remove(atMs: atMs)
        unsaved.insert(id)
    }

    /// 通知の順番が済んだ（鳴らし始めた・この場面では鳴らさないと決めた）。
    public mutating func alerted(_ event: ChatEvent) {
        guard let row = rows[event.id], !row.alerted else { return }
        // 鳴らしているあいだに連打が増えていたら、その分は残す。
        if case .gift(let gift) = event, gift.comboCount < row.comboCount ?? 0 { return }
        rows[event.id]?.alerted = true
        unsaved.insert(event.id)
    }

    /// 一覧に出す分。消された・追放された人の分は入れない。
    public var list: [ChatEvent] { order.compactMap { rows[$0] }.filter { $0.removedAtMs == nil }.map(\.event) }

    /// 名前を消したものも含めた、届いたことのある全部の `ChatEvent.dedupeKey`。連打は、1つ目からの全部。
    public var knownKeys: [String] {
        order.compactMap { rows[$0] }.flatMap { row in
            row.kind == .gift ? (1...max(row.comboCount ?? 1, 1)).map { "\(row.id)#\($0)" } : [row.id]
        }
    }

    /// まだ鳴らしていないもののうち、`sinceMs` 以降に送られた分。
    public func toAlert(sinceMs: Int64) -> [ChatEvent] {
        order.compactMap { rows[$0] }.filter { !$0.alerted && $0.removedAtMs == nil && $0.publishedAtMs >= sinceMs }.map(\.event)
    }

    public var totals: SupportTotals { Self.totals(order.compactMap { rows[$0] }) }

    static func totals(_ rows: [SupportRow]) -> SupportTotals {
        var totals = SupportTotals()
        for row in rows {
            switch row.kind {
            case .superChat, .superSticker:
                guard let amount = row.amount else { continue }
                if let index = totals.money.firstIndex(where: { $0.currency == amount.currency }) {
                    let before = totals.money[index]
                    totals.money[index] = MoneyTotal(currency: amount.currency, micros: before.micros &+ amount.micros, count: before.count + 1)
                } else {
                    totals.money.append(MoneyTotal(currency: amount.currency, micros: amount.micros, count: 1))
                }
            case .newMember: totals.newMembers += 1
            case .membershipGift: totals.giftedMembers += row.giftCount ?? 0
            case .gift: totals.jewels += Int64(row.jewels ?? 0) * Int64(row.comboCount ?? 1)
            case .memberUpgrade, .milestone: continue
            }
        }
        // 同じ件数なら、先に届いた通貨を先に。
        totals.money = totals.money.enumerated().sorted { ($1.element.count, $0.offset) < ($0.element.count, $1.offset) }.map(\.element)
        return totals
    }

    /// これから書く行を取り出す。書けなければ `keep` で戻す。
    mutating func takeUnsaved() -> [SupportRow] {
        defer { unsaved = [] }
        return order.filter(unsaved.contains).compactMap { rows[$0] }
    }

    mutating func keep(_ rows: [SupportRow]) { unsaved.formUnion(rows.map(\.id)) }
}
