import Foundation

public enum SpamReason: String, Sendable {
    /// 同じ人が同じ文をくり返した。
    case repeated = "REPEATED"

    /// 同じ人が短い間に大量に投稿した。
    case flood = "FLOOD"

    /// 違う人が、リンクの付いた同じ文を続けて投稿した。
    case copiedLink = "COPIED_LINK"
}

public struct SpamSuspect: Equatable, Sendable {
    public let event: ChatEvent.Text
    public let reason: SpamReason
}

public struct SpamRules: Equatable, Sendable {
    public let windowMs: Int64
    public let repeatedCount: Int
    public let floodCount: Int
    public let floodWindowMs: Int64
    public let copiedLinkAuthors: Int
    /// 見比べるために覚えておく件数。
    public let remembered: Int

    public init() {
        windowMs = 60_000
        repeatedCount = 4
        floodCount = 10
        floodWindowMs = 10_000
        copiedLinkAuthors = 3
        remembered = 5_000
    }

    public init(
        windowMs: Int64 = 60_000,
        repeatedCount: Int = 4,
        floodCount: Int = 10,
        floodWindowMs: Int64 = 10_000,
        copiedLinkAuthors: Int = 3,
        remembered: Int = 5_000
    ) throws {
        try require(repeatedCount > 1 && floodCount > 1 && copiedLinkAuthors > 1, "疑う回数は2以上")
        try require(floodWindowMs >= 1 && floodWindowMs <= windowMs && remembered > 0, "見比べる幅が正しくない")
        self.windowMs = windowMs
        self.repeatedCount = repeatedCount
        self.floodCount = floodCount
        self.floodWindowMs = floodWindowMs
        self.copiedLinkAuthors = copiedLinkAuthors
        self.remembered = remembered
    }
}

/// 迷惑かもしれないコメントを選び出す（F-10「スパムの整理」）。**選ぶだけで、消さない・追放しない。** 決めるのは配信者。
/// 端末の中だけで、直近の文と回数しか見ない。配信者とモデレーターは対象にしない。
///
/// `ChatHub.batches` で受け取った順に渡す。
public struct SpamDetector: Sendable {
    private struct Seen {
        let atMs: Int64
        let authorId: String
        let text: String
        let hasLink: Bool
    }

    /// Android と同じ ICU の正規表現（Swift の `Regex` は `\b` の決まりが違う）。
    private static let link = try? NSRegularExpression(
        pattern: #"https?://|www\.|\b[a-z0-9-]+\.(com|net|org|jp|me|ly|gg|io|link|shop|xyz|site|top)\b"#,
        options: .caseInsensitive
    )

    private let rules: SpamRules

    /// 見た順。先頭の `head` 件は忘れた分で、溜まったらまとめて詰める。
    private var recent: [Seen] = []
    private var head = 0
    private var byAuthor: [String: [Seen]] = [:]

    /// リンクの付いた文ごとの、投稿した人と回数。
    private var linkAuthors: [String: [String: Int]] = [:]

    public init(rules: SpamRules = SpamRules()) {
        self.rules = rules
    }

    /// 疑いがあれば理由を返す。
    public mutating func check(_ event: ChatEvent.Text) -> SpamSuspect? {
        if event.author.isOwner || event.author.isModerator { return nil }
        let seen = Seen(
            atMs: event.publishedAtMs, authorId: event.author.channelId,
            text: Self.normalized(event.text), hasLink: Self.hasLink(event.text)
        )
        remember(seen)
        let mine = byAuthor[seen.authorId] ?? []
        let reason: SpamReason
        if seen.hasLink && (linkAuthors[seen.text]?.count ?? 0) >= rules.copiedLinkAuthors {
            reason = .copiedLink
        } else if mine.count(where: { $0.text == seen.text }) >= rules.repeatedCount {
            reason = .repeated
        } else if mine.count(where: { $0.atMs > seen.atMs - rules.floodWindowMs }) >= rules.floodCount {
            reason = .flood
        } else {
            return nil
        }
        return SpamSuspect(event: event, reason: reason)
    }

    private mutating func remember(_ seen: Seen) {
        recent.append(seen)
        byAuthor[seen.authorId, default: []].append(seen)
        if seen.hasLink { linkAuthors[seen.text, default: [:]][seen.authorId, default: 0] += 1 }
        while recent.count - head > rules.remembered || recent[head].atMs <= seen.atMs - rules.windowMs {
            forget(recent[head])
            head += 1
        }
        if head > rules.remembered {
            recent.removeFirst(head)
            head = 0
        }
    }

    private mutating func forget(_ old: Seen) {
        byAuthor[old.authorId]?.removeFirst()
        if byAuthor[old.authorId]?.isEmpty == true { byAuthor[old.authorId] = nil }
        guard old.hasLink, let times = linkAuthors[old.text]?[old.authorId] else { return }
        linkAuthors[old.text]?[old.authorId] = times == 1 ? nil : times - 1
        if linkAuthors[old.text]?.isEmpty == true { linkAuthors[old.text] = nil }
    }

    private static func hasLink(_ text: String) -> Bool {
        link?.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    /// 全角・大文字・空白だけを変えたものを、同じ文とみなす。
    private static func normalized(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isWhitespace }
    }
}
