import Foundation

/// 公開中の配信。`liveChatId` が nil なら、まだ始まっていない・終わった・コメントが無効のどれか。
public struct PublicLive: Equatable, Sendable {
    public let videoId: String
    public let title: String
    public let liveChatId: String?
    public let concurrentViewers: Int64?

    public init(videoId: String, title: String, liveChatId: String?, concurrentViewers: Int64? = nil) {
        self.videoId = videoId
        self.title = title
        self.liveChatId = liveChatId
        self.concurrentViewers = concurrentViewers
    }
}

/// ログインなしで、動画の URL からコメント欄を見つける。見つけた `PublicLive.liveChatId` を、
/// 同じ鍵で作った `YouTubeChatSource` に渡せば、コメントを読める。
/// 非公開・メンバー限定の配信は読めない（`notFound`）。送信・非表示・追放にはログインが要る。
public struct PublicLiveLookup: Sendable {
    private let http: YouTubeHTTP

    /// `key` は `ApiCredential.key`。
    public init(
        transport: any HTTPTransport,
        key: ApiCredential,
        quota: any QuotaLedger,
        clock: any LiveClock,
        origin: String = YouTubeOrigin.api
    ) {
        http = YouTubeHTTP(transport: transport, credential: key, quota: quota, origin: origin, clock: clock)
    }

    /// `urlOrId` は動画の URL か ID。読めない形なら、要求を送らずに `invalidRequest`。
    public func find(_ urlOrId: String) async throws -> PublicLive {
        guard let id = YouTubeURL.videoId(urlOrId) else { throw LiveApiError(.invalidRequest, reason: "invalidVideoUrl") }
        let reply = try await http.get(.videosList, "videos", [("part", "id,snippet,liveStreamingDetails"), ("id", id)])
        guard let item = reply.items.first else { throw LiveApiError(.notFound, reason: "videoNotFound") }
        let live = item["liveStreamingDetails"]
        return PublicLive(
            videoId: id,
            title: item["snippet"]["title"].text ?? "",
            liveChatId: live["activeLiveChatId"].text,
            concurrentViewers: live["concurrentViewers"].int64
        )
    }
}

public enum YouTubeURL {
    /// 共有・ブラウザ・埋め込み・Studio のどの形の URL からでも動画の ID を取り出す。違うサイトの URL や、読めない形なら nil。
    public static func videoId(_ urlOrId: String) -> String? {
        let text = urlOrId.trimmingCharacters(in: .whitespacesAndNewlines)
        if isId(text) { return text }
        guard let parts = URLComponents(string: text.contains("://") ? text : "https://\(text)"),
              ["http", "https"].contains(parts.scheme?.lowercased()), let host = parts.host?.lowercased()
        else { return nil }
        let path = parts.path.split(separator: "/").map(String.init)
        let id: String?
        if host == "youtu.be" {
            id = path.first
        } else if host == "studio.youtube.com" {
            id = path.count > 1 && path[0] == "video" ? path[1] : nil
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
            switch path.first {
            case "watch": id = parts.queryItems?.first { $0.name == "v" }?.value
            case "live", "shorts", "embed", "v": id = path.count > 1 ? path[1] : nil
            default: id = nil
            }
        } else {
            id = nil
        }
        return id.flatMap { isId($0) ? $0 : nil }
    }

    private static func isId(_ text: String) -> Bool {
        text.utf8.count == 11 && text.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "_"), UInt8(ascii: "-"): true
            default: false
            }
        }
    }
}
