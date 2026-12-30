import Foundation
import LiveCore

/// 規約への同意と、操作する名義と、コメントの相手を隠す・報告するための値。
extension AppModel {
    /// 同意するまでは、カメラにも通信にも触らない。
    public var hasConsented: Bool { agreed || settings.consentVersion >= services.legal.version }

    public func consent() {
        guard !hasConsented else { return }
        // 端末の空きが無くて残せなくても、開いているあいだは使えるようにする。次に開いたときに、もう一度聞く。
        agreed = true
        home()
        let version = services.legal.version
        change { $0.consentVersion = version }
        beginOnline()
    }

    /// 「どの配信に、どのチャンネルとして操作するか」の1文。
    public func actingText(on broadcastTitle: String? = nil) -> String {
        let target = broadcastTitle.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : "配信「\($0)」を、" } ?? ""
        if let name = account.channel?.title { return "\(target)「\(name)」として操作します" }
        if account.loading { return "操作するチャンネルを読み込んでいます" }
        return "\(target)ログインしているチャンネルとして操作します。名前は読めていません"
    }

    /// コメントを読んでいる配信のページ。
    public var watchingUrl: URL? { (status.broadcast?.watchUrl ?? status.publicLive.map { "https://www.youtube.com/watch?v=\($0.videoId)" }).flatMap(URL.init(string:)) }

    /// この端末と配信の画面にだけ出さない。YouTube には何もしない。
    public func hide(_ author: ChatAuthor) {
        services.parts.chat?.hideAuthor(author)
        say("隠しました。「コメントの管理」から戻せます")
    }

    public func show(_ author: ChatAuthor) { services.parts.chat?.showAuthor(channelId: author.channelId) }
}
