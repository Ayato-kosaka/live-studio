import LiveCore

/// 配信1回ぶんの、まだ書いていない記録。配信の側はここに足すだけで、書くのは待たない。
///
/// 書けなかった分は `keep` で戻し、次にまとめて書く。計測は1日ぶん・出来事は1,000件を超えたら、古い方から諦める。
/// 投げ銭は諦めない。
public struct SessionBook: Sendable {
    private static let maxMarks = 1_000

    public let start: SessionStart
    public var minutes = MinuteRecorder()
    public var reactions: ReactionRecorder
    /// 読んでいる枠の投げ銭。YouTube を読んでいなければ nil。
    public private(set) var support: SupportLedger?
    private var broadcast: BroadcastRecord?
    public private(set) var isSignedOut = false
    private var titleInput: String?
    private var marks: [(seq: Int, mark: SessionMark)] = []
    private var nextSeq = 0
    private var startSaved = false
    private var broadcastSaved = true
    private var titleSaved = true

    public init(_ start: SessionStart) {
        self.start = start
        titleInput = start.titleInput
        reactions = ReactionRecorder(startedAtEpochMs: start.header.startedAtEpochMs)
    }

    /// ログアウトしたあとの、ログインして読んだ枠ではない。
    public func accepts(_ broadcast: BroadcastRecord) -> Bool { !(isSignedOut && broadcast.access == .account) }

    /// この枠を読み始めた。`ledger` は、前に書いた分を読み戻したもの。
    public mutating func open(_ broadcast: BroadcastRecord, ledger: SupportLedger) {
        guard accepts(broadcast) else { return }
        if support?.broadcastId != broadcast.id { reactions = ReactionRecorder(startedAtEpochMs: start.header.startedAtEpochMs) }
        self.broadcast = broadcast
        broadcastSaved = false
        support = ledger
    }

    /// 題などが変わった。
    public mutating func update(_ broadcast: BroadcastRecord) {
        guard self.broadcast?.id == broadcast.id, self.broadcast != broadcast else { return }
        self.broadcast = broadcast
        broadcastSaved = false
    }

    /// 配信中に、利用者が題を入れ直した。
    public mutating func retitle(_ title: String) {
        titleInput = title
        titleSaved = false
    }

    public mutating func mark(_ mark: SessionMark) {
        marks.append((nextSeq, mark.forRecord()))
        nextSeq += 1
        if marks.count > Self.maxMarks { marks.removeFirst() }
    }

    public mutating func accept(_ events: [ChatEvent], nowEpochMs: Int64) {
        guard support != nil else { return }
        reactions.accept(events, nowEpochMs: nowEpochMs)
        support?.accept(events)
    }

    public mutating func statistics(atEpochMs: Int64, viewers: Int64?, likes: Int64?) {
        guard support != nil else { return }
        reactions.statistics(atEpochMs: atEpochMs, viewers: viewers, likes: likes)
    }

    public mutating func alerted(_ event: ChatEvent) { support?.alerted(event) }

    /// ログアウトした。ログインして読んだ枠なら、この回はもう、YouTube から受け取ったものを書かない。
    public mutating func signedOut() {
        isSignedOut = true
        if broadcast?.access == .account { forgetYouTube() }
    }

    /// この回はもう、YouTube から受け取ったものを書かない。
    public mutating func forgetYouTube() {
        support = nil
        broadcast = nil
        broadcastSaved = true
        reactions = ReactionRecorder(startedAtEpochMs: start.header.startedAtEpochMs)
    }

    /// 次に書く分を取り出す。
    public mutating func take(nowEpochMs: Int64) -> SessionPage {
        defer { (startSaved, broadcastSaved, titleSaved, marks) = (true, true, true, []) }
        return SessionPage(
            start: start, isFirst: !startSaved, nowEpochMs: nowEpochMs, titleInput: startSaved && titleSaved ? nil : titleInput,
            broadcast: broadcastSaved ? nil : broadcast, broadcastId: support?.broadcastId, minutes: minutes.take(), marks: marks,
            reactions: support == nil ? [] : reactions.take(), support: support?.takeUnsaved() ?? []
        )
    }

    /// 書けなかった分を戻す。
    public mutating func keep(_ page: SessionPage) {
        if page.isFirst { startSaved = false }
        if page.titleInput != nil { titleSaved = false }
        minutes.keep(page.minutes)
        marks = Array((page.marks + marks).suffix(Self.maxMarks))
        guard let support, page.broadcastId == support.broadcastId else { return }
        if page.broadcast != nil { broadcastSaved = false }
        reactions.keep(page.reactions)
        self.support?.keep(page.support)
    }
}

/// 1つの取引で書く分。
public struct SessionPage: Sendable {
    let start: SessionStart
    let isFirst: Bool
    let nowEpochMs: Int64
    let titleInput: String?
    let broadcast: BroadcastRecord?
    let broadcastId: String?
    let minutes: [SessionMinute]
    let marks: [(seq: Int, mark: SessionMark)]
    let reactions: [YouTubeMinute]
    let support: [SupportRow]

    /// 端末で測ったものと、利用者が入れたものだけ。
    var withoutYouTube: SessionPage {
        SessionPage(
            start: start, isFirst: isFirst, nowEpochMs: nowEpochMs, titleInput: titleInput, broadcast: nil, broadcastId: nil, minutes: minutes,
            marks: marks, reactions: [], support: []
        )
    }
}

/// 書けなかった、終わった配信。書けるようになるまで持つ。
public struct UnsavedSession: Sendable {
    public private(set) var recap: Recap
    private var page: SessionPage?
    private let end: SessionEnd

    /// `page` は、まだ書いていない分。
    public init(recap: Recap, page: SessionPage?, end: SessionEnd) {
        self.recap = recap
        self.page = page
        self.end = end
    }

    /// 書けたら true。何度行っても、同じ行になる。
    public func save(to history: History) -> Bool {
        if let page, !history.write(page) { return false }
        return history.finish(recap.id, end)
    }

    /// あとで書くときにも、YouTube から受け取ったものを戻さない。
    public mutating func forgetYouTube() {
        recap = recap.withoutYouTube
        page = page?.withoutYouTube
    }

    /// YouTube の側で終えられた。
    public mutating func completed(_ broadcastId: String) {
        if recap.leftOpenBroadcastId == broadcastId { recap.leftOpenBroadcastId = nil }
    }
}
