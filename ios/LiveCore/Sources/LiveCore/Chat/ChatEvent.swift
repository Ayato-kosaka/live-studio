import Foundation

/// 投稿した人。普通のコメントの分は配信中だけ持つ。保存するのは投げ銭・加入の名前だけで、28日で消す（仕様8章）。
public struct ChatAuthor: Codable, Hashable, Sendable {
    public let channelId: String
    public let displayName: String
    public let avatarUrl: String?
    public let isOwner: Bool
    public let isModerator: Bool
    public let isMember: Bool
    public let isVerified: Bool

    public init(
        channelId: String,
        displayName: String,
        avatarUrl: String? = nil,
        isOwner: Bool = false,
        isModerator: Bool = false,
        isMember: Bool = false,
        isVerified: Bool = false
    ) {
        self.channelId = channelId
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.isOwner = isOwner
        self.isModerator = isModerator
        self.isMember = isMember
        self.isVerified = isVerified
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            channelId: try c.value(.channelId),
            displayName: try c.value(.displayName),
            avatarUrl: try c.decodeIfPresent(String.self, forKey: .avatarUrl),
            isOwner: try c.value(.isOwner, or: false),
            isModerator: try c.value(.isModerator, or: false),
            isMember: try c.value(.isMember, or: false),
            isVerified: try c.value(.isVerified, or: false)
        )
    }
}

/// 投げ銭の額。`micros` は通貨の 100万分の1（1,750,000 = 1.75）。
/// 画面に出すのは YouTube が返した `display`。`micros` どうしの足し算は、`currency` が同じときだけ。
public struct ChatAmount: Codable, Hashable, Sendable {
    public let micros: Int64
    public let currency: String
    public let display: String

    public init(micros: Int64, currency: String, display: String) {
        self.micros = micros
        self.currency = currency
        self.display = display
    }
}

public struct PollOption: Codable, Hashable, Sendable {
    public let text: String
    public let tally: Int64?

    public init(text: String, tally: Int64? = nil) {
        self.text = text
        self.tally = tally
    }
}

/// コメント欄に流れる出来事1件。YouTube の `liveChatMessage` をアプリの言葉に直したもの。
///
/// - `id` は YouTube が付けた ID
/// - `publishedAtMs` は投稿時刻（壁時計のミリ秒）
/// - `dedupeKey` が同じものは1件として扱う。ふつうは `id` と同じだが、違うものがある:
///   `Gift` は連打のあいだ同じ ID のまま回数だけ増えて届き、`Poll` は開始と終了が同じ ID で届き、
///   `Deleted` は消された元の ID で届く。どれも ID だけで除くと、取りこぼしになる
public enum ChatEvent: Hashable, Sendable {
    case text(Text)
    case superChat(SuperChat)
    case superSticker(SuperSticker)
    case newMember(NewMember)
    case memberMilestone(MemberMilestone)
    case membershipGift(MembershipGift)
    case membershipGiftReceived(MembershipGiftReceived)
    case gift(Gift)
    case poll(Poll)
    case deleted(Deleted)
    case userBanned(UserBanned)
    case notice(Notice)

    public var id: String {
        switch self {
        case .text(let e): e.id
        case .superChat(let e): e.id
        case .superSticker(let e): e.id
        case .newMember(let e): e.id
        case .memberMilestone(let e): e.id
        case .membershipGift(let e): e.id
        case .membershipGiftReceived(let e): e.id
        case .gift(let e): e.id
        case .poll(let e): e.id
        case .deleted(let e): e.id
        case .userBanned(let e): e.id
        case .notice(let e): e.id
        }
    }

    public var publishedAtMs: Int64 {
        switch self {
        case .text(let e): e.publishedAtMs
        case .superChat(let e): e.publishedAtMs
        case .superSticker(let e): e.publishedAtMs
        case .newMember(let e): e.publishedAtMs
        case .memberMilestone(let e): e.publishedAtMs
        case .membershipGift(let e): e.publishedAtMs
        case .membershipGiftReceived(let e): e.publishedAtMs
        case .gift(let e): e.publishedAtMs
        case .poll(let e): e.publishedAtMs
        case .deleted(let e): e.publishedAtMs
        case .userBanned(let e): e.publishedAtMs
        case .notice(let e): e.publishedAtMs
        }
    }

    public var dedupeKey: String {
        switch self {
        case .gift(let e): "\(e.id)#\(e.comboCount)"
        case .poll(let e): "\(e.id)#\(e.isOpen ? "open" : "closed")"
        case .deleted(let e): "\(e.id)#deleted"
        default: id
        }
    }

    /// 投稿した人。人の投稿ではない出来事では nil。
    public var author: ChatAuthor? {
        switch self {
        case .text(let e): e.author
        case .superChat(let e): e.author
        case .superSticker(let e): e.author
        case .newMember(let e): e.author
        case .memberMilestone(let e): e.author
        case .membershipGift(let e): e.author
        case .membershipGiftReceived(let e): e.author
        case .gift(let e): e.author
        case .poll, .deleted, .userBanned, .notice: nil
        }
    }

    /// 間引いてはいけない出来事（投げ銭・メンバー加入）。画面の間引きは効かせず、一覧に残す数も普通のコメントとは別に数える。
    public var isSupport: Bool {
        switch self {
        case .superChat, .superSticker, .newMember, .memberMilestone, .membershipGift, .membershipGiftReceived, .gift: true
        case .text, .poll, .deleted, .userBanned, .notice: false
        }
    }

    /// 間引いてよいのは普通のコメントだけ。
    public var isText: Bool {
        if case .text = self { true } else { false }
    }
}

/// 投げ銭・メンバー加入だと確かめた出来事。
public struct SupportEvent: Hashable, Sendable {
    public let event: ChatEvent
    public let author: ChatAuthor

    public init?(_ event: ChatEvent) {
        guard event.isSupport, let author = event.author else { return nil }
        self.event = event
        self.author = author
    }
}

extension ChatEvent {
    public struct Text: Codable, Hashable, Sendable {
        public let id: String
        public let publishedAtMs: Int64
        public let author: ChatAuthor
        public let text: String

        public init(
            id: String,
            publishedAtMs: Int64,
            author: ChatAuthor,
            text: String
        ) {
            self.id = id
            self.publishedAtMs = publishedAtMs
            self.author = author
            self.text = text
        }
    }

    public struct SuperChat: Codable, Hashable, Sendable {
        public let id: String
        public let publishedAtMs: Int64
        public let author: ChatAuthor
        public let amount: ChatAmount
        /// YouTube の段。額が大きいほど大きい。
        public let tier: Int
        public let text: String

        public init(
            id: String,
            publishedAtMs: Int64,
            author: ChatAuthor,
            amount: ChatAmount,
            tier: Int,
            text: String = ""
        ) {
            self.id = id
            self.publishedAtMs = publishedAtMs
            self.author = author
            self.amount = amount
            self.tier = tier
            self.text = text
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                publishedAtMs: try c.value(.publishedAtMs),
                author: try c.value(.author),
                amount: try c.value(.amount),
                tier: try c.value(.tier),
                text: try c.value(.text, or: "")
            )
        }
    }

    public struct SuperSticker: Codable, Hashable, Sendable {
        public let id: String
        public let publishedAtMs: Int64
        public let author: ChatAuthor
        public let amount: ChatAmount
        public let tier: Int
        public let stickerId: String
        public let altText: String

        public init(
            id: String,
            publishedAtMs: Int64,
            author: ChatAuthor,
            amount: ChatAmount,
            tier: Int,
            stickerId: String,
            altText: String = ""
        ) {
            self.id = id
            self.publishedAtMs = publishedAtMs
            self.author = author
            self.amount = amount
            self.tier = tier
            self.stickerId = stickerId
            self.altText = altText
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                publishedAtMs: try c.value(.publishedAtMs),
                author: try c.value(.author),
                amount: try c.value(.amount),
                tier: try c.value(.tier),
                stickerId: try c.value(.stickerId),
                altText: try c.value(.altText, or: "")
            )
        }
    }

    /// メンバー加入、または段の引き上げ（`isUpgrade`）。
    public struct NewMember: Codable, Hashable, Sendable {
        public let id: String
        public let publishedAtMs: Int64
        public let author: ChatAuthor
        public let level: String
        public let isUpgrade: Bool

        public init(
            id: String,
            publishedAtMs: Int64,
            author: ChatAuthor,
            level: String = "",
            isUpgrade: Bool = false
        ) {
            self.id = id
            self.publishedAtMs = publishedAtMs
            self.author = author
            self.level = level
            self.isUpgrade = isUpgrade
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                publishedAtMs: try c.value(.publishedAtMs),
                author: try c.value(.author),
                level: try c.value(.level, or: ""),
                isUpgrade: try c.value(.isUpgrade, or: false)
            )
        }
    }

    /// メンバー継続の節目。
    public struct MemberMilestone: Codable, Hashable, Sendable {
        public let id: String
        public let publishedAtMs: Int64
        public let author: ChatAuthor
        public let level: String
        public let months: Int
        public let text: String

        public init(
            id: String,
            publishedAtMs: Int64,
            author: ChatAuthor,
            level: String = "",
            months: Int,
            text: String = ""
        ) {
            self.id = id
            self.publishedAtMs = publishedAtMs
            self.author = author
            self.level = level
            self.months = months
            self.text = text
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                publishedAtMs: try c.value(.publishedAtMs),
                author: try c.value(.author),
                level: try c.value(.level, or: ""),
                months: try c.value(.months),
                text: try c.value(.text, or: "")
            )
        }
    }

    /// メンバーシップを他の人に贈った。`author` は贈った人。
    public struct MembershipGift: Codable, Hashable, Sendable {
        public let id: String
        public let publishedAtMs: Int64
        public let author: ChatAuthor
        public let level: String
        public let count: Int

        public init(
            id: String,
            publishedAtMs: Int64,
            author: ChatAuthor,
            level: String = "",
            count: Int
        ) {
            self.id = id
            self.publishedAtMs = publishedAtMs
            self.author = author
            self.level = level
            self.count = count
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                publishedAtMs: try c.value(.publishedAtMs),
                author: try c.value(.author),
                level: try c.value(.level, or: ""),
                count: try c.value(.count)
            )
        }
    }

    /// 贈られたメンバーシップを受け取った。`author` は受け取った人。
    public struct MembershipGiftReceived: Codable, Hashable, Sendable {
        public let id: String
        public let publishedAtMs: Int64
        public let author: ChatAuthor
        public let level: String
        public let gifterChannelId: String?
        /// 対になる `MembershipGift` の ID。贈った側の通知と二重に鳴らさないために使う。
        public let giftEventId: String?

        public init(
            id: String,
            publishedAtMs: Int64,
            author: ChatAuthor,
            level: String = "",
            gifterChannelId: String? = nil,
            giftEventId: String? = nil
        ) {
            self.id = id
            self.publishedAtMs = publishedAtMs
            self.author = author
            self.level = level
            self.gifterChannelId = gifterChannelId
            self.giftEventId = giftEventId
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                publishedAtMs: try c.value(.publishedAtMs),
                author: try c.value(.author),
                level: try c.value(.level, or: ""),
                gifterChannelId: try c.decodeIfPresent(String.self, forKey: .gifterChannelId),
                giftEventId: try c.decodeIfPresent(String.self, forKey: .giftEventId)
            )
        }
    }

    /// ジュエルで贈るギフト。連打は同じ `id` のまま `comboCount` が増えて届く。
    public struct Gift: Codable, Hashable, Sendable {
        public let id: String
        public let publishedAtMs: Int64
        public let author: ChatAuthor
        public let name: String
        public let jewels: Int
        public let comboCount: Int
        public let imageUrl: String?
        public let altText: String

        public init(
            id: String,
            publishedAtMs: Int64,
            author: ChatAuthor,
            name: String,
            jewels: Int,
            comboCount: Int = 1,
            imageUrl: String? = nil,
            altText: String = ""
        ) {
            self.id = id
            self.publishedAtMs = publishedAtMs
            self.author = author
            self.name = name
            self.jewels = jewels
            self.comboCount = comboCount
            self.imageUrl = imageUrl
            self.altText = altText
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                id: try c.value(.id),
                publishedAtMs: try c.value(.publishedAtMs),
                author: try c.value(.author),
                name: try c.value(.name),
                jewels: try c.value(.jewels),
                comboCount: try c.value(.comboCount, or: 1),
                imageUrl: try c.decodeIfPresent(String.self, forKey: .imageUrl),
                altText: try c.value(.altText, or: "")
            )
        }
    }

    /// 投票の開始・終了。票は配信者の認可で読んだときだけ入る。
    public struct Poll: Codable, Hashable, Sendable {
        public let id: String
        public let publishedAtMs: Int64
        public let question: String
        public let options: [PollOption]
        public let isOpen: Bool

        public init(
            id: String,
            publishedAtMs: Int64,
            question: String,
            options: [PollOption],
            isOpen: Bool
        ) {
            self.id = id
            self.publishedAtMs = publishedAtMs
            self.question = question
            self.options = options
            self.isOpen = isOpen
        }
    }

    /// `id` のコメントが消された。`id` は消された元のコメントの ID。表示・固定からも消す。
    public struct Deleted: Codable, Hashable, Sendable {
        public let id: String
        public let publishedAtMs: Int64

        public init(
            id: String,
            publishedAtMs: Int64
        ) {
            self.id = id
            self.publishedAtMs = publishedAtMs
        }
    }

    /// 追放・一時停止。`bannedChannelId` のコメントを表示・固定からも消す。`durationSec` が nil なら恒久。
    public struct UserBanned: Codable, Hashable, Sendable {
        public let id: String
        public let publishedAtMs: Int64
        public let bannedChannelId: String
        public let durationSec: Int64?

        public init(
            id: String,
            publishedAtMs: Int64,
            bannedChannelId: String,
            durationSec: Int64? = nil
        ) {
            self.id = id
            self.publishedAtMs = publishedAtMs
            self.bannedChannelId = bannedChannelId
            self.durationSec = durationSec
        }
    }

    /// YouTube からのお知らせ（メンバー限定の開始・終了）。`text` は表示用の文。
    public struct Notice: Codable, Hashable, Sendable {
        public let id: String
        public let publishedAtMs: Int64
        public let text: String

        public init(
            id: String,
            publishedAtMs: Int64,
            text: String
        ) {
            self.id = id
            self.publishedAtMs = publishedAtMs
            self.text = text
        }
    }
}

extension ChatEvent: Codable {
    public init(from decoder: any Decoder) throws {
        switch try decoder.typeName() {
        case "text": self = .text(try Text(from: decoder))
        case "superChat": self = .superChat(try SuperChat(from: decoder))
        case "superSticker": self = .superSticker(try SuperSticker(from: decoder))
        case "newMember": self = .newMember(try NewMember(from: decoder))
        case "memberMilestone": self = .memberMilestone(try MemberMilestone(from: decoder))
        case "membershipGift": self = .membershipGift(try MembershipGift(from: decoder))
        case "membershipGiftReceived": self = .membershipGiftReceived(try MembershipGiftReceived(from: decoder))
        case "gift": self = .gift(try Gift(from: decoder))
        case "poll": self = .poll(try Poll(from: decoder))
        case "deleted": self = .deleted(try Deleted(from: decoder))
        case "userBanned": self = .userBanned(try UserBanned(from: decoder))
        case "notice": self = .notice(try Notice(from: decoder))
        case let name: throw decoder.unknownType(name)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .text(let e): try encoder.encode(type: "text", e)
        case .superChat(let e): try encoder.encode(type: "superChat", e)
        case .superSticker(let e): try encoder.encode(type: "superSticker", e)
        case .newMember(let e): try encoder.encode(type: "newMember", e)
        case .memberMilestone(let e): try encoder.encode(type: "memberMilestone", e)
        case .membershipGift(let e): try encoder.encode(type: "membershipGift", e)
        case .membershipGiftReceived(let e): try encoder.encode(type: "membershipGiftReceived", e)
        case .gift(let e): try encoder.encode(type: "gift", e)
        case .poll(let e): try encoder.encode(type: "poll", e)
        case .deleted(let e): try encoder.encode(type: "deleted", e)
        case .userBanned(let e): try encoder.encode(type: "userBanned", e)
        case .notice(let e): try encoder.encode(type: "notice", e)
        }
    }
}
