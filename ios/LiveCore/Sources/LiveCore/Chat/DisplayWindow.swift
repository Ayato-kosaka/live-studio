/// 画面に出すコメントの選び方。間引くのは普通のコメントだけ。
///
/// 持つ数は、普通のコメントと、投げ銭・加入（`isSupport`）で別に数える。いっしょに数えると、どちらかが多いときに
/// もう片方が押し出される。どちらにも上限があるので、何時間続けてもメモリは増えない（仕様6章）。
///
/// 届いた分はいったん `pending` に置き、`tick` のたびに少しずつ画面へ移す。list で数百件がまとめて届いても、
/// 一瞬で流れ去らずに、次に届くまでの間へならして見せるため。
struct DisplayWindow {
    /// 1秒ぶん。
    private static let minSpreadTicks: Int64 = 4

    /// 10秒ぶん。これより遅らせると、返事をしたいコメントが古くなる。
    private static let maxSpreadTicks: Int64 = 40

    private let config: ChatHubConfig
    private var pending: [ChatEvent] = []
    private var pendingTexts = 0
    private var shown: [ChatEvent] = []
    private var changed = false
    private(set) var skippedTexts: Int64 = 0

    init(config: ChatHubConfig) {
        self.config = config
    }

    /// まだ画面へ移していない分があるか。
    var hasPending: Bool { !pending.isEmpty }

    /// `spreadMs` は、この分を画面へならす時間（次に届くまでの見込み）。
    mutating func add(_ events: [ChatEvent], spreadMs: Int64) {
        pending += events
        pendingTexts += events.count(where: \.isText)
        pending.keepNewest(config.retainedSupport, where: \.isSupport)
        let ticks = min(max(spreadMs / config.displayIntervalMs, Self.minSpreadTicks), Self.maxSpreadTicks)
        let excess = pendingTexts - Int(ticks) * config.displayTextPerUpdate
        if excess > 0 {
            pending.dropOldestTexts(excess)
            pendingTexts -= excess
            skippedTexts += Int64(excess)
        }
    }

    /// 1回分を画面へ移す。画面が変わったら新しい一覧、変わらなければ nil。
    mutating func tick() -> [ChatEvent]? {
        var texts = 0
        var moved = 0
        for event in pending {
            if event.isText {
                if texts == config.displayTextPerUpdate { break }
                texts += 1
            }
            moved += 1
        }
        if moved > 0 {
            shown += pending.prefix(moved)
            pending.removeFirst(moved)
            pendingTexts -= texts
            changed = true
        }
        guard changed else { return nil }
        changed = false
        shown.keepNewest(config.retainedEvents) { !$0.isSupport }
        shown.keepNewest(config.retainedSupport, where: \.isSupport)
        return shown
    }

    func find(_ eventId: String) -> ChatEvent? {
        shown.last { $0.id == eventId } ?? pending.last { $0.id == eventId }
    }

    mutating func removeAll(where matches: (ChatEvent) -> Bool) {
        let before = shown.count
        shown.removeAll(where: matches)
        if shown.count != before { changed = true }
        pending.removeAll(where: matches)
        pendingTexts = pending.count(where: \.isText)
    }

    mutating func clear() {
        self = DisplayWindow(config: config)
        changed = true
    }
}

extension [ChatEvent] {
    /// `counted` に当たるものを、新しい順に `limit` 件だけ残す。
    fileprivate mutating func keepNewest(_ limit: Int, where counted: (ChatEvent) -> Bool) {
        var left = count(where: counted) - limit
        guard left > 0 else { return }
        removeAll { event in
            guard left > 0, counted(event) else { return false }
            left -= 1
            return true
        }
    }
}
