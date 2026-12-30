/// コメントの非表示・追放（F-10）。YouTube に効いてから、手元の画面と映像の固定からも消す。
/// YouTube で失敗したのに手元だけ消えると、視聴者にはまだ見えていることに配信者が気づけないため、順を逆にしない。
public struct ChatModerator: Sendable {
    /// `stoppedBy` が nil でなければ、その理由で途中で止めた。
    public struct HideResult: Equatable, Sendable {
        public let hidden: [String]
        public let stoppedBy: LiveApiError.Kind?
    }

    private let api: any LiveApi
    private let hub: any ChatHub
    private let liveChatId: String

    public init(api: any LiveApi, hub: any ChatHub, liveChatId: String) {
        self.api = api
        self.hub = hub
        self.liveChatId = liveChatId
    }

    /// 1件を非表示にする。もう消えていたら成功とみなす。
    public func hide(messageId: String) async throws {
        do {
            try await api.deleteChat(messageId: messageId)
        } catch let error as LiveApiError where error.kind == .notFound {
        }
        hub.removeLocally(eventId: messageId)
    }

    /// まとめて非表示にする。1件20単位を使う。1件の失敗では止めないが、割り当て切れ・認可切れは残りも必ず失敗するのでそこで止める。
    public func hideAll(messageIds: [String]) async throws -> HideResult {
        var hidden: [String] = []
        var tried: Set<String> = []
        for id in messageIds where tried.insert(id).inserted {
            do {
                try await hide(messageId: id)
                hidden.append(id)
            } catch let error as LiveApiError {
                if error.kind == .quotaExceeded || error.kind == .unauthorized {
                    return HideResult(hidden: hidden, stoppedBy: error.kind)
                }
            }
        }
        return HideResult(hidden: hidden, stoppedBy: nil)
    }

    /// 追放。`durationSec` があれば一時停止。1回200単位。返り値は `undo` に渡す ID。
    public func ban(channelId: String, durationSec: Int64? = nil) async throws -> String {
        let banId = try await api.ban(liveChatId: liveChatId, channelId: channelId, durationSec: durationSec)
        hub.removeAuthorLocally(channelId: channelId)
        return banId
    }

    /// 追放を解く。消したコメントは戻らず、これから投稿される分が見えるようになる。
    public func undo(banId: String) async throws {
        try await api.unban(banId: banId)
    }
}
