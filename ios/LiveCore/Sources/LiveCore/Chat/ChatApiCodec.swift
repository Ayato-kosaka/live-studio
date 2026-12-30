import Foundation

/// `liveChatMessages.streamList`・`list` の応答を `ChatPage` にする。
/// 欄の出所: https://developers.google.com/youtube/v3/live/docs/liveChatMessages （2026-12-30 確認）
///
/// 1件だけ形が変わっていても残りを捨てないように、読めない項目だけを落とし、読めない欄は無いものとして扱う。
package enum ChatApiCodec {
    /// `banDurationSeconds` の既定。
    private static let defaultTimeoutSec: Int64 = 300

    /// 応答の形でなければ投げる。`nowMs` は、投稿時刻が読めないときの代わり。
    package static func decodePage(_ data: Data, nowMs: Int64) throws -> ChatPage {
        let page = try JSONDecoder().decode(Page.self, from: data)
        var events = page.items.compactMap { event($0, nowMs) }
        // 途中から見始めたときは、進行中の投票が items に入らず、ここだけに来る。
        if let poll = page.activePollItem.flatMap({ event($0, nowMs) }), !events.contains(where: { $0.dedupeKey == poll.dedupeKey }) {
            events.insert(poll, at: 0)
        }
        return ChatPage(
            events: events,
            nextPageToken: page.nextPageToken.nonEmpty,
            pollingIntervalMs: page.pollingIntervalMillis,
            offlineAtMs: Timestamp.parse(page.offlineAt)
        )
    }

    private static func event(_ item: Item, _ nowMs: Int64) -> ChatEvent? {
        let id = item.id
        let snippet = item.snippet
        let at = Timestamp.parse(snippet.publishedAt) ?? nowMs
        let who = item.author
        let author = ChatAuthor(
            channelId: who?.channelId ?? snippet.authorChannelId ?? "",
            displayName: who?.displayName ?? "",
            avatarUrl: who?.profileImageUrl.nonEmpty,
            isOwner: who?.isChatOwner ?? false,
            isModerator: who?.isChatModerator ?? false,
            isMember: who?.isChatSponsor ?? false,
            isVerified: who?.isVerified ?? false
        )
        let details = snippet.details
        switch snippet.type {
        case "textMessageEvent":
            return .text(.init(id: id, publishedAtMs: at, author: author, text: details?.text("messageText") ?? snippet.displayMessage ?? ""))
        case "tombstone":
            return .deleted(.init(id: id, publishedAtMs: at))
        case "superChatEvent":
            guard let details else { return nil }
            return .superChat(.init(
                id: id, publishedAtMs: at, author: author, amount: amount(details),
                tier: details.int("tier") ?? 1, text: details.text("userComment") ?? ""
            ))
        case "superStickerEvent":
            guard let details else { return nil }
            let sticker = details.child("superStickerMetadata")
            return .superSticker(.init(
                id: id, publishedAtMs: at, author: author, amount: amount(details), tier: details.int("tier") ?? 1,
                stickerId: sticker?.text("stickerId") ?? "", altText: sticker?.text("altText") ?? ""
            ))
        case "newSponsorEvent":
            return .newMember(.init(
                id: id, publishedAtMs: at, author: author,
                level: details?.text("memberLevelName") ?? "", isUpgrade: details?.bool("isUpgrade") ?? false
            ))
        case "memberMilestoneChatEvent":
            guard let details else { return nil }
            return .memberMilestone(.init(
                id: id, publishedAtMs: at, author: author, level: details.text("memberLevelName") ?? "",
                months: details.int("memberMonth") ?? 0, text: details.text("userComment") ?? ""
            ))
        case "membershipGiftingEvent":
            guard let details else { return nil }
            return .membershipGift(.init(
                id: id, publishedAtMs: at, author: author, level: details.text("giftMembershipsLevelName") ?? "",
                count: details.int("giftMembershipsCount") ?? 0
            ))
        case "giftMembershipReceivedEvent":
            return .membershipGiftReceived(.init(
                id: id, publishedAtMs: at, author: author, level: details?.text("memberLevelName") ?? "",
                gifterChannelId: details?.text("gifterChannelId"),
                giftEventId: details?.text("associatedMembershipGiftingMessageId")
            ))
        case "giftEvent":
            guard let details else { return nil }
            return .gift(.init(
                id: id, publishedAtMs: at, author: author, name: details.text("giftName") ?? "",
                jewels: details.int("jewelsAmount") ?? 0, comboCount: max(details.int("comboCount") ?? 1, 1),
                imageUrl: details.text("giftUrl").nonEmpty, altText: details.text("altText") ?? ""
            ))
        case "pollEvent":
            guard let details else { return nil }
            let metadata = details.child("metadata")
            return .poll(.init(
                id: id, publishedAtMs: at, question: metadata?.text("questionText") ?? "",
                options: (metadata?.children("options") ?? []).map {
                    PollOption(text: $0.text("optionText") ?? "", tally: $0.int64("tally"))
                },
                isOpen: details.text("status") != "closed"
            ))
        case "userBannedEvent":
            guard let details, let banned = details.child("bannedUserDetails")?.text("channelId") else { return nil }
            let isTemporary = details.text("banType") == "temporary"
            return .userBanned(.init(
                id: id, publishedAtMs: at, bannedChannelId: banned,
                durationSec: isTemporary ? details.int64("banDurationSeconds") ?? defaultTimeoutSec : nil
            ))
        case "chatEndedEvent", "fanFundingEvent":
            // 廃止済み。終了は 403 の liveChatEnded で分かる。
            return nil
        default:
            // お知らせ（メンバー限定の開始・終了）と、YouTube が後から足した種類。知らない種類も、文があれば落とさずに見せる。
            return snippet.displayMessage.nonEmpty.map { .notice(.init(id: id, publishedAtMs: at, text: $0)) }
        }
    }

    private static func amount(_ details: Fields) -> ChatAmount {
        ChatAmount(
            micros: details.int64("amountMicros") ?? 0,
            currency: details.text("currency") ?? "",
            display: details.text("amountDisplayString") ?? ""
        )
    }

    private struct Page: Decodable {
        let nextPageToken: String?
        let pollingIntervalMillis: Int64?
        let offlineAt: String?
        let items: [Item]
        let activePollItem: Item?

        init(from decoder: any Decoder) throws {
            let page = Fields(try decoder.container(keyedBy: Name.self))
            nextPageToken = page.text("nextPageToken")
            pollingIntervalMillis = page.int64("pollingIntervalMillis")
            offlineAt = page.text("offlineAt")
            items = page.children("items").compactMap(Item.init)
            activePollItem = page.child("activePollItem").flatMap(Item.init)
        }
    }

    private struct Item {
        let id: String
        let snippet: Snippet
        let author: Author?

        init?(_ fields: Fields) {
            guard let id = fields.text("id"), let snippet = fields.child("snippet").flatMap(Snippet.init) else { return nil }
            self.id = id
            self.snippet = snippet
            author = fields.child("authorDetails").map(Author.init)
        }
    }

    private struct Author {
        let channelId: String?
        let displayName: String
        let profileImageUrl: String?
        let isVerified: Bool
        let isChatOwner: Bool
        let isChatSponsor: Bool
        let isChatModerator: Bool

        init(_ fields: Fields) {
            channelId = fields.text("channelId")
            displayName = fields.text("displayName") ?? ""
            profileImageUrl = fields.text("profileImageUrl")
            isVerified = fields.bool("isVerified") ?? false
            isChatOwner = fields.bool("isChatOwner") ?? false
            isChatSponsor = fields.bool("isChatSponsor") ?? false
            isChatModerator = fields.bool("isChatModerator") ?? false
        }
    }

    private struct Snippet {
        /// 種類と、その中身が入る欄の名前。
        private static let detailsField = [
            "textMessageEvent": "textMessageDetails",
            "superChatEvent": "superChatDetails",
            "superStickerEvent": "superStickerDetails",
            "newSponsorEvent": "newSponsorDetails",
            "memberMilestoneChatEvent": "memberMilestoneChatDetails",
            "membershipGiftingEvent": "membershipGiftingDetails",
            "giftMembershipReceivedEvent": "giftMembershipReceivedDetails",
            "giftEvent": "giftDetails",
            "pollEvent": "pollDetails",
            "userBannedEvent": "userBannedDetails",
        ]

        let type: String
        let authorChannelId: String?
        let publishedAt: String?
        let displayMessage: String?
        let details: Fields?

        init?(_ fields: Fields) {
            guard let type = fields.text("type") else { return nil }
            self.type = type
            authorChannelId = fields.text("authorChannelId")
            publishedAt = fields.text("publishedAt")
            displayMessage = fields.text("displayMessage")
            details = Self.detailsField[type].flatMap(fields.child)
        }
    }

    private struct Name: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init(_ name: String) { stringValue = name }
        init?(stringValue: String) { self.init(stringValue) }
        init?(intValue: Int) { nil }
    }

    /// オブジェクト1つ。数は、数でも文字でも読む（YouTube は大きい数を文字で返す）。形が違う欄は nil。
    private struct Fields {
        private let container: KeyedDecodingContainer<Name>

        init(_ container: KeyedDecodingContainer<Name>) {
            self.container = container
        }

        func text(_ name: String) -> String? {
            has(name) ? try? container.decode(String.self, forKey: Name(name)) : nil
        }

        func bool(_ name: String) -> Bool? {
            has(name) ? try? container.decode(Bool.self, forKey: Name(name)) : nil
        }

        func int64(_ name: String) -> Int64? {
            if let text = text(name) { return Int64(text) }
            return has(name) ? try? container.decode(Int64.self, forKey: Name(name)) : nil
        }

        func int(_ name: String) -> Int? { int64(name).flatMap { Int(exactly: $0) } }

        func child(_ name: String) -> Fields? {
            has(name) ? (try? container.nestedContainer(keyedBy: Name.self, forKey: Name(name))).map(Fields.init) : nil
        }

        func children(_ name: String) -> [Fields] {
            guard has(name), let list = try? container.decode([Lossy].self, forKey: Name(name)) else { return [] }
            return list.compactMap(\.fields)
        }

        private func has(_ name: String) -> Bool { container.contains(Name(name)) }
    }

    private struct Lossy: Decodable {
        let fields: Fields?

        init(from decoder: any Decoder) throws {
            fields = (try? decoder.container(keyedBy: Name.self)).map(Fields.init)
        }
    }
}

extension String? {
    /// 空の文字は、無いのと同じに扱う。
    fileprivate var nonEmpty: String? { flatMap { $0.isEmpty ? nil : $0 } }
}
