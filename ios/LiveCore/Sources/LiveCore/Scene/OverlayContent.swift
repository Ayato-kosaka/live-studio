/// 映像に載せる、そのときどきの中身。場面（置き場所と見た目）とは別に渡す。場面を切り替えても中身は続く。
public struct OverlayContent: Equatable, Sendable {
    public var pinnedComment: ChatEvent?
    /// いま鳴らす通知。続けて届いた分は、出し終わるまで App の側で順番待ちにする（捨てない）。
    public var alert: SupportEvent?
    /// 重ねて流すコメント（`Layer.Comments`）。古い順で、`SceneCodec.maxComments` 件まで。場面に置いていないときは空のまま渡す。
    public var comments: [ChatEvent]
    /// いま出す字幕（`Layer.Captions`）。話していないときは nil。
    public var caption: String?
    public var reaction: Reaction?

    public init(
        pinnedComment: ChatEvent? = nil,
        alert: SupportEvent? = nil,
        comments: [ChatEvent] = [],
        caption: String? = nil,
        reaction: Reaction? = nil
    ) {
        self.pinnedComment = pinnedComment
        self.alert = alert
        self.comments = comments
        self.caption = caption
        self.reaction = reaction
    }
}

/// 1回押して出す、感情の効果（F-25）。
public enum ReactionKind: String, Codable, Sendable, CaseIterable {
    case laugh = "LAUGH"
    case surprise = "SURPRISE"
    case love = "LOVE"
    case sad = "SAD"
    case angry = "ANGRY"
    case clap = "CLAP"
    case cheer = "CHEER"
    case thanks = "THANKS"
}

/// `id` は押すたびに増やす。同じ種類を続けて押しても、2回目として出せるように。
public struct Reaction: Equatable, Sendable {
    public let id: Int64
    public let kind: ReactionKind

    public init(id: Int64, kind: ReactionKind) {
        self.id = id
        self.kind = kind
    }
}
