import Foundation

public struct LegalSpan: Codable, Equatable, Sendable {
    public var text: String
    public var url: String?
    public var bold: Bool?
}

public struct LegalBlock: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case title, heading, subheading, text, item }

    public var kind: Kind
    public var spans: [LegalSpan]
}

public enum LegalDocument: String, CaseIterable, Hashable, Sendable {
    case privacy
    case terms

    public var title: String { self == .privacy ? "プライバシーポリシー" : "利用規約" }
}

/// プライバシーポリシーと利用規約。圏外でも、公開のページが無くても読めるように、本文を端末の中に持つ。
/// 中身は `legal/legal.json`（両 OS で同じ）。
public struct Legal: Codable, Equatable, Sendable {
    /// 扱う情報や使いみちが増えたら上がる。上がったら、同意を取り直す。
    public var version: Int
    /// 前の版からの違い。取り直すときに見せる。
    public var changes: String
    /// 公開のページ。まだ無ければ空。
    public var privacyUrl: String
    public var termsUrl: String
    public var privacy: [LegalBlock]
    public var terms: [LegalBlock]

    public init(contentsOf file: URL) throws { self = try JSONDecoder().decode(Legal.self, from: Data(contentsOf: file)) }

    public func blocks(_ document: LegalDocument) -> [LegalBlock] { document == .privacy ? privacy : terms }

    public func url(_ document: LegalDocument) -> URL? {
        let text = document == .privacy ? privacyUrl : termsUrl
        return text.isEmpty ? nil : URL(string: text)
    }
}

/// ほかの会社の、決まったページ。
public enum OfficialPages {
    public static let youtube = URL(string: "https://www.youtube.com/")!
    public static let youtubeTerms = URL(string: "https://www.youtube.com/t/terms")!
    /// 端末から送るボタンのそばに出すよう、YouTube API の利用規約 9.1 が決めている URL。
    public static let youtubeMobileTerms = URL(string: "https://m.youtube.com/terms")!
    public static let googlePrivacy = URL(string: "https://www.google.com/policies/privacy")!
    /// Google アカウントで、アプリへの許可を取り消すところ。
    public static let googlePermissions = URL(string: "https://security.google.com/settings/security/permissions")!

    /// YouTube のチャンネルのページ。
    public static func channel(_ id: String) -> URL { youtube.appendingPathComponent("channel").appendingPathComponent(id) }
}
