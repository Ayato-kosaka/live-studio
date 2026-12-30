/// 開始からの時刻と値。
public struct InsightPoint: Codable, Equatable, Sendable {
    public let atMs: Int64
    public let value: Int64

    public init(atMs: Int64, value: Int64) {
        self.atMs = atMs
        self.value = value
    }
}

/// 1つの通貨の合計。通貨をまたいで足さない（換算の率が分からないため）。
public struct MoneyTotal: Codable, Equatable, Sendable {
    public let currency: String
    public let micros: Int64
    public let count: Int

    public init(currency: String, micros: Int64, count: Int) {
        self.currency = currency
        self.micros = micros
        self.count = count
    }
}

/// 終えたあとに見せる、配信の移り変わり（F-34）。コメントの本文・投稿した人・送った人は持たない。
///
/// `viewers` は区切りごとの最大、`chat` は区切りごとの件数で、どちらも `stepMs` きざみ。値が無い区切りは入れない。
public struct SessionInsights: Codable, Equatable, Sendable {
    public var stepMs: Int64
    public var viewers: [InsightPoint] = []
    public var chat: [InsightPoint] = []
    /// コメントが集まった1分間。多い順。
    public var chatPeaks: [InsightPoint] = []
    /// スーパーチャットとステッカー。多い順。
    public var money: [MoneyTotal] = []
    public var newMembers = 0
    public var giftedMembers = 0
    /// ギフトの Jewels の合計。
    public var jewels: Int64 = 0
    /// 最後に読めた高評価の数。
    public var likes: Int64?

    public init(stepMs: Int64) {
        self.stepMs = stepMs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stepMs = try c.value(.stepMs)
        viewers = try c.value(.viewers, or: [])
        chat = try c.value(.chat, or: [])
        chatPeaks = try c.value(.chatPeaks, or: [])
        money = try c.value(.money, or: [])
        newMembers = try c.value(.newMembers, or: 0)
        giftedMembers = try c.value(.giftedMembers, or: 0)
        jewels = try c.value(.jewels, or: 0)
        likes = try c.decodeIfPresent(Int64.self, forKey: .likes)
    }

    public var nonEmpty: SessionInsights? { isEmpty ? nil : self }

    public var isEmpty: Bool {
        viewers.isEmpty && chat.isEmpty && money.isEmpty && newMembers == 0 && giftedMembers == 0 && jewels == 0 && likes == nil
    }
}

/// 配信中に `SessionInsights` を数える。1件ずつは持たず、区切りごとの数だけを持つので、何時間続けても使うメモリは変わらない。
public struct InsightsRecorder: Sendable {
    private static let minuteMs: Int64 = 60_000
    /// 1分きざみで24時間。それより長い配信は、きざみが倍になる。
    private static let slots = 1_440
    private static let maxPoints = 240
    private static let maxMs: Int64 = 30 * 24 * 60 * minuteMs
    private static let none: Int64 = -1
    private static let maxCombos = 200
    private static let maxCurrencies = 100
    private static let peaks = 3
    private static let peakApartMin = 5
    private static let peakMin = 5.0

    private let startedAtEpochMs: Int64
    private let slackMs: Int64
    private var minutesPerSlot = 1
    private var chat = [Int64](repeating: 0, count: slots)
    private var viewers = [Int64](repeating: none, count: slots)
    private var used = 0
    /// 通貨が初めて届いた順。
    private var money: [MoneyTotal] = []
    private var newMembers = 0
    private var giftedMembers = 0
    private var jewels: Int64 = 0
    private var likes: Int64?
    /// 連打の途中のギフト。同じ ID で数だけが増えて届くので、増えた分だけを足す。古い順。
    private var combos: [(id: String, count: Int)] = []

    /// `slackMs` は、時計のずれの見込み。つないだ直後に届く始める前の投稿は、これより前なら数えない。
    public init(startedAtEpochMs: Int64, slackMs: Int64 = 10_000) {
        self.startedAtEpochMs = startedAtEpochMs
        self.slackMs = slackMs
    }

    /// 重複を除いた後のコメント（`ChatHub.batches`）を渡す。`nowEpochMs` はいまの時刻。
    public mutating func accept(_ events: [ChatEvent], nowEpochMs: Int64) {
        for event in events where event.publishedAtMs >= startedAtEpochMs - slackMs {
            // 端末より先の時刻が届いても、まだ来ていない区切りには入れない。
            if event.isText || event.isSupport { chat[slot(min(event.publishedAtMs, nowEpochMs) - startedAtEpochMs)] += 1 }
            count(event)
        }
    }

    private mutating func count(_ event: ChatEvent) {
        switch event {
        case .superChat(let e): add(e.amount)
        case .superSticker(let e): add(e.amount)
        case .newMember(let e): if !e.isUpgrade { newMembers += 1 }
        case .membershipGift(let e): giftedMembers += e.count
        case .gift(let e): add(e)
        default: break
        }
    }

    /// 1分ごとに残しておいた数を戻す。
    public mutating func restore(minute: Int64, viewers: Int64?, likes: Int64?, chat: Int64) {
        let atMs = max(minute, 0) * Self.minuteMs
        statistics(atEpochMs: startedAtEpochMs + atMs, viewers: viewers, likes: likes)
        if chat > 0 { self.chat[slot(atMs)] += chat }
    }

    /// 残しておいた投げ銭・加入を戻す。コメントの件数には、もう入っている。
    public mutating func restore(support: [ChatEvent]) {
        for event in support where event.publishedAtMs >= startedAtEpochMs - slackMs { count(event) }
    }

    /// 読めた数。nil は「分からない」なので、前の値を消さない。
    public mutating func statistics(atEpochMs: Int64, viewers: Int64?, likes: Int64?) {
        if let likes { self.likes = likes }
        guard let viewers else { return }
        let slot = slot(atEpochMs - startedAtEpochMs)
        self.viewers[slot] = max(self.viewers[slot], viewers)
    }

    private mutating func add(_ gift: ChatEvent.Gift) {
        let combo = max(gift.comboCount, 1)
        let index = combos.lastIndex { $0.id == gift.id }
        let before = index.map { combos[$0].count } ?? 0
        guard combo > before else { return }
        if let index {
            combos[index].count = combo
        } else {
            if combos.count == Self.maxCombos { combos.removeFirst() }
            combos.append((gift.id, combo))
        }
        jewels += Int64(gift.jewels) * Int64(combo - before)
    }

    private mutating func add(_ amount: ChatAmount) {
        if let index = money.firstIndex(where: { $0.currency == amount.currency }) {
            let before = money[index]
            money[index] = MoneyTotal(currency: amount.currency, micros: before.micros + amount.micros, count: before.count + 1)
        } else if money.count < Self.maxCurrencies {
            // 通貨の種類は限られるが、壊れた応答で増え続けないように止める。
            money.append(MoneyTotal(currency: amount.currency, micros: amount.micros, count: 1))
        }
    }

    private mutating func slot(_ atMs: Int64) -> Int {
        // 端末の時計が飛ぶと、とんでもない先になる。まとめ直しを際限なく続けないように切る。
        let minute = Int(min(max(atMs, 0), Self.maxMs) / Self.minuteMs)
        while minute / minutesPerSlot >= Self.slots { halve() }
        let slot = minute / minutesPerSlot
        used = max(used, slot + 1)
        return slot
    }

    /// 入りきらなくなったら、となりどうしをまとめて、きざみを倍にする。
    private mutating func halve() {
        for i in 0..<Self.slots / 2 {
            chat[i] = chat[2 * i] + chat[2 * i + 1]
            viewers[i] = max(viewers[2 * i], viewers[2 * i + 1])
        }
        for i in Self.slots / 2..<Self.slots {
            chat[i] = 0
            viewers[i] = Self.none
        }
        used = (used + 1) / 2
        minutesPerSlot *= 2
    }

    /// いままでの分。グラフは240点までに間引く。
    public func snapshot() -> SessionInsights {
        let merge = max(1, (used + Self.maxPoints - 1) / Self.maxPoints)
        var insights = SessionInsights(stepMs: Int64(merge * minutesPerSlot) * Self.minuteMs)
        for start in stride(from: 0, to: used, by: merge) {
            let slots = start..<min(start + merge, used)
            let atMs = Int64(start * minutesPerSlot) * Self.minuteMs
            let most = viewers[slots].max() ?? Self.none
            if most != Self.none { insights.viewers.append(InsightPoint(atMs: atMs, value: most)) }
            let total = chat[slots].reduce(0, +)
            if total > 0 { insights.chat.append(InsightPoint(atMs: atMs, value: total)) }
        }
        insights.chatPeaks = chatPeaks()
        // 同じ数なら、先に届いた通貨を先に。Swift の並べ替えは順を保つと決まっていないので、番号も比べる。
        insights.money = money.enumerated().sorted { ($1.element.count, $0.offset) < ($0.element.count, $1.offset) }.map(\.element)
        insights.newMembers = newMembers
        insights.giftedMembers = giftedMembers
        insights.jewels = jewels
        insights.likes = likes
        return insights
    }

    /// 多い順に3つ。近すぎるものは同じ盛り上がりとみなす。平らな配信で無理に選ばないように、平均の倍に届かないものは出さない。
    private func chatPeaks() -> [InsightPoint] {
        let total = chat[0..<used].reduce(0, +)
        let floor = max(Self.peakMin, 2 * Double(total) / Double(max(used, 1)))
        var picked: [Int] = []
        for slot in (0..<used).sorted(by: { (chat[$1], $0) < (chat[$0], $1) }) {
            if Double(chat[slot]) < floor || picked.count == Self.peaks { break }
            if picked.allSatisfy({ abs($0 - slot) * minutesPerSlot >= Self.peakApartMin }) { picked.append(slot) }
        }
        return picked.map { InsightPoint(atMs: Int64($0 * minutesPerSlot) * Self.minuteMs, value: chat[$0]) }
    }
}
