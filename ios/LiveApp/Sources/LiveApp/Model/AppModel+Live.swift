import LiveCore

/// 配信中の画面の表示と、お礼の控え。どちらも手元だけのことで、YouTube には何もしない。
extension AppModel {
    public var view: LiveView { live.chosen ?? (settings.showComments ? .both : .video) }

    /// 「両方」と「映像」は、次の配信でも同じ表示から始める。
    public func show(_ view: LiveView) {
        live.chosen = view
        if view != .comments, settings.showComments != (view == .both) { change { $0.showComments = view == .both } }
    }

    /// お礼がまだの物を、古い順に見せる。
    public func showOwed() {
        live.filter = .money
        live.chosen = .comments
    }

    /// 読んでいる配信。
    private var chatId: String? { status.broadcast?.liveChatId ?? status.publicLive?.liveChatId }

    public var gifts: Gifts { Gifts(comments, done: settings.thanked.chatId == chatId ? settings.thanked.ids : []) }

    public func thank(_ gift: ChatEvent) {
        changeThanked { $0.insert(gift.id) }
        live.thanked(gift)
    }

    public func undoThanks(_ gift: ChatEvent) {
        changeThanked { $0.remove(gift.id) }
        live.thanked(nil)
    }

    private func changeThanked(_ change: @escaping @Sendable (inout Set<String>) -> Void) {
        guard let chatId else { return }
        self.change {
            var ids = $0.thanked.chatId == chatId ? $0.thanked.ids : []
            change(&ids)
            $0.thanked = Thanked(chatId: chatId, ids: ids)
        }
    }

    /// 配信が始まってからの移り変わり。
    public func insights() async -> SessionInsights? { await services.controller.insights() }
}
