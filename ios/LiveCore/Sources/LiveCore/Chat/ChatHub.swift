/// 既定値は仕様6章。
public struct ChatHubConfig: Equatable, Sendable {
    /// 画面用に持つ普通のコメントの上限。超えたら古いものから捨てる。
    public let retainedEvents: Int
    /// 画面用に持つ投げ銭・加入の上限。普通のコメントとは別に数え、超えたら古いものから捨てる。件数と合計は変わらない。
    public let retainedSupport: Int
    /// 重複を見分けるために覚えておく `ChatEvent.dedupeKey` の数。先頭から開き直したときに再び届く量より十分大きくする。
    public let dedupeWindow: Int
    /// 画面への通知の最短の間隔。毎秒4回。
    public let displayIntervalMs: Int64
    /// 1回の通知で画面に足す普通のコメントの上限。人が読める量に間引く。
    public let displayTextPerUpdate: Int
    /// 受け手1つあたりの、渡し待ちの上限。
    public let subscriberCapacity: Int

    /// 仕様6章の既定値。
    public init() {
        retainedEvents = 2_000
        retainedSupport = 2_000
        dedupeWindow = 50_000
        displayIntervalMs = 250
        displayTextPerUpdate = 10
        subscriberCapacity = 10_000
    }

    public init(
        retainedEvents: Int = 2_000,
        retainedSupport: Int = 2_000,
        dedupeWindow: Int = 50_000,
        displayIntervalMs: Int64 = 250,
        displayTextPerUpdate: Int = 10,
        subscriberCapacity: Int = 10_000
    ) throws {
        try require(retainedEvents > 0 && retainedSupport > 0, "保持の上限は1以上")
        try require(dedupeWindow >= max(retainedEvents, retainedSupport), "重複の記憶は保持の上限以上")
        try require(displayIntervalMs >= 250, "画面への通知は毎秒4回まで（仕様6章）")
        try require(displayTextPerUpdate > 0, "画面に足す数は1以上")
        try require(subscriberCapacity > 0, "渡し待ちの上限は1以上")
        self.retainedEvents = retainedEvents
        self.retainedSupport = retainedSupport
        self.dedupeWindow = dedupeWindow
        self.displayIntervalMs = displayIntervalMs
        self.displayTextPerUpdate = displayTextPerUpdate
        self.subscriberCapacity = subscriberCapacity
    }
}

public enum ChatConnection: String, Sendable {
    case stopped = "STOPPED"
    case connecting = "CONNECTING"
    case live = "LIVE"

    /// 失敗して、間を空けて開き直す途中。画面には最後の表示を残す。
    case retrying = "RETRYING"

    /// 1日の割り当てを使い切って止めた。
    case quotaExhausted = "QUOTA_EXHAUSTED"

    /// 認可・権限の問題で止めた。利用者の操作が要る。
    case authRequired = "AUTH_REQUIRED"

    /// 配信のチャットが終わった。
    case ended = "ENDED"
}

/// コメント取得の状態と数。数は間引く前の正確な値で、`ChatHub.start` からの累計。
public struct ChatHubState: Equatable, Sendable {
    public var connection: ChatConnection = .stopped
    public var sourceKind: ChatSourceKind?
    /// 重複を除いた後の件数。
    public var received: Int64 = 0
    public var receivedSupport: Int64 = 0
    public var duplicates: Int64 = 0
    /// 今日の割り当ての残り（単位）。
    public var quotaRemaining: Int?
    /// 割り当てを保たせるために、開き直しの前に空けている間隔。この間に届いた分は、次に開いたときにまとめて届く（遅れるだけで、失わない）。
    public var currentIntervalMs: Int64 = 0

    public init() {}
}

/// 画面に出す分。
public struct ChatDisplay: Equatable, Sendable {
    /// 画面に足してよいコメント。古い順。消された・追放された人の分は含まない。
    public var events: [ChatEvent]
    /// 間引いて画面に出さなかった普通のコメントの累計。
    public var skippedTexts: Int64

    public init(events: [ChatEvent] = [], skippedTexts: Int64 = 0) {
        self.events = events
        self.skippedTexts = skippedTexts
    }
}

/// 同じ配信の前の回までに受け取った投げ銭・加入。アプリが落ちたあとの続きで、一覧に戻し、二度知らせないために渡す。
public struct EarlierSupport: Equatable, Sendable {
    /// 古い順。消された分も入れる（もう一度届いたときに、受け手に渡さないため）。
    public var events: [ChatEvent]
    /// `events` のうち、消された分の ID。一覧に戻さない。
    public var removedIds: Set<String>

    public init(events: [ChatEvent] = [], removedIds: Set<String> = []) {
        self.events = events
        self.removedIds = removedIds
    }
}

/// 受け手に渡す束。
public struct ChatBatch: Equatable, Sendable {
    /// 届いた順。重複は除いてある。
    public let events: [ChatEvent]
    /// 受け手が遅く、渡し待ちの上限を超えたために捨てた普通のコメントの数（この束の直前まで）。ふだんは 0。
    public let missedTexts: Int64

    public init(events: [ChatEvent], missedTexts: Int64 = 0) {
        self.events = events
        self.missedTexts = missedTexts
    }
}

/// コメントの窓口。**アプリの中で YouTube のコメントを取りに行くのは、これ1つだけ**（F-09）。
/// 画面・映像への固定・投げ銭の通知・記録は、全部ここから受け取る。
///
/// 実装が守ること（仕様6章）:
/// - 重複は `ChatEvent.dedupeKey` で除く。受け手には同じものを二度渡さない
/// - 取得は streamList、使えないとき（`unsupported`・くり返す失敗）は list に切り替える
/// - 要求の前に `QuotaLedger` に記録し、残りに応じて間隔を延ばす。残りが無ければ止める
/// - 受け手の1つが遅くても、ほかの受け手と取得を止めない
/// - 投げ銭・メンバー加入は間引かず、受け手（`batches`）には全件を渡す。画面用の一覧だけは、新しい順に `retainedSupport` 件まで
/// - 端末の中だけで動き、コメントの本文と投稿者をログに書かない
///
/// どの関数も、どのスレッドから呼んでもよい。
public protocol ChatHub: AnyObject, Sendable {
    var state: StateValue<ChatHubState> { get }

    /// 画面用。間引き済みで、更新は毎秒4回まで。
    var display: StateValue<ChatDisplay> { get }

    /// 映像に固定しているコメント。消された・投稿者が追放されたら自動で nil になる。
    var pinned: StateValue<ChatEvent?> { get }

    /// 全件の受け口。記録・投げ銭の通知に使う。呼ぶたびに独立した渡し待ちを持ち、**呼んだ後に届いた分**から渡す。
    /// 渡し待ちが上限を超えたら普通のコメントだけを捨て、数を `ChatBatch.missedTexts` で知らせる。
    /// 読むのをやめる（取り消し・破棄）と外れる。`subscriber` は計測の記録に出す名前（例 "alert"・"recorder"）。
    func batches(subscriber: String) -> ChatBatches

    /// 取得を始める。既に同じ `liveChatId` で動いていれば何もしない。別の ID なら、前のものを止めて数を 0 から始める。
    /// `earlier` は、別の ID で始めるときだけ使う。一覧には出すが、受け手には渡さず、数にも入れない。
    func start(liveChatId: String, earlier: EarlierSupport)

    /// 取得を止める。画面の表示と固定は残す。
    func stop()

    /// 保持しているコメントを固定する。見つからなければ false。
    @discardableResult
    func pin(eventId: String) -> Bool

    func unpin()

    /// 非表示にした直後に、YouTube からの知らせを待たずに手元から消す。
    func removeLocally(eventId: String)

    /// 追放した直後に、その人のコメントを手元から消す。いままでに投稿した分は、後から届いても画面に出さない。
    func removeAuthorLocally(channelId: String)

    /// このアプリの中だけで隠している人。新しい順。別の配信に替えるまで、メモリにだけ持つ。
    /// `batches` には隠した人の分も渡す（数と投げ銭の記録のため）。画面や映像に出す受け手は、自分で除く。
    var hidden: StateValue<[ChatAuthor]> { get }

    /// その人の、これまでとこれからのコメントを画面に出さない。YouTube には知らせないので、割り当ても使わない。
    func hideAuthor(_ author: ChatAuthor)

    /// これから届く分から、また出す。
    func showAuthor(channelId: String)
}

extension ChatHub {
    public func start(liveChatId: String) { start(liveChatId: liveChatId, earlier: EarlierSupport()) }
}
