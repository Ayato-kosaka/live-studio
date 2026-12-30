/// 映像に載せる、そのときどきの中身。場面（置き場所と見た目）とは別に渡す。場面を切り替えても中身は続く。
public struct OverlayContent: Equatable, Sendable {
    public var pinnedComment: ChatEvent?
    /// いま鳴らす通知。続けて届いた分は、出し終わるまで App の側で順番待ちにする（捨てない）。
    public var alert: SupportEvent?

    public init(pinnedComment: ChatEvent? = nil, alert: SupportEvent? = nil) {
        self.pinnedComment = pinnedComment
        self.alert = alert
    }
}
