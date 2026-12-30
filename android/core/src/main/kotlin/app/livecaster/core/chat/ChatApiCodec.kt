package app.livecaster.core.chat

import app.livecaster.core.youtube.parseTime
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

/**
 * `liveChatMessages.streamList`・`list` の応答を [ChatPage] にする。
 * 欄の出所: https://developers.google.com/youtube/v3/live/docs/liveChatMessages （2026-12-30 確認）
 */
internal object ChatApiCodec {
    @OptIn(ExperimentalSerializationApi::class)
    private val json = Json {
        ignoreUnknownKeys = true
        coerceInputValues = true
        explicitNulls = false
    }

    /** 応答の形でなければ [SerializationException]。[nowMs] は、投稿時刻が読めないときの代わり。 */
    fun decodePage(text: String, nowMs: Long): ChatPage {
        val page = try {
            json.decodeFromString(Page.serializer(), text)
        } catch (_: SerializationException) {
            // 1件だけ形が変わっていても、残りを捨てない。
            lenientPage(json.parseToJsonElement(text))
        }
        val events = page.items.mapNotNull { it.toEvent(nowMs) }
        // 途中から見始めたときは、進行中の投票が items に入らず、ここだけに来る。
        val poll = page.activePollItem?.toEvent(nowMs)?.takeIf { active -> events.none { it.dedupeKey == active.dedupeKey } }
        return ChatPage(
            events = if (poll == null) events else listOf(poll) + events,
            nextPageToken = page.nextPageToken?.ifEmpty { null },
            pollingIntervalMs = page.pollingIntervalMillis,
            offlineAtMs = parseTime(page.offlineAt),
        )
    }

    private fun lenientPage(root: JsonElement): Page {
        val fields = root as? JsonObject ?: throw SerializationException("応答がオブジェクトではない")
        val envelope = json.decodeFromJsonElement(Page.serializer(), JsonObject(fields - "items" - "activePollItem"))
        fun item(element: JsonElement): Item? = try {
            json.decodeFromJsonElement(Item.serializer(), element)
        } catch (_: SerializationException) {
            null
        }
        return envelope.copy(
            items = (fields["items"] as? List<*>).orEmpty().mapNotNull { item(it as JsonElement) },
            activePollItem = fields["activePollItem"]?.let(::item),
        )
    }

    private fun Item.toEvent(nowMs: Long): ChatEvent? {
        val at = parseTime(snippet.publishedAt) ?: nowMs
        val who = authorDetails
        val author = ChatAuthor(
            channelId = who?.channelId ?: snippet.authorChannelId.orEmpty(),
            displayName = who?.displayName.orEmpty(),
            avatarUrl = who?.profileImageUrl?.ifEmpty { null },
            isOwner = who?.isChatOwner ?: false,
            isModerator = who?.isChatModerator ?: false,
            isMember = who?.isChatSponsor ?: false,
            isVerified = who?.isVerified ?: false,
        )
        return when (snippet.type) {
            "textMessageEvent" -> ChatEvent.Text(id, at, author, snippet.textMessageDetails?.messageText ?: snippet.displayMessage.orEmpty())
            "tombstone" -> ChatEvent.Deleted(id, at)
            "superChatEvent" -> snippet.superChatDetails?.let {
                ChatEvent.SuperChat(id, at, author, it.amount(), it.tier, it.userComment)
            }
            "superStickerEvent" -> snippet.superStickerDetails?.let {
                val sticker = it.superStickerMetadata
                ChatEvent.SuperSticker(id, at, author, it.amount(), it.tier, sticker?.stickerId.orEmpty(), sticker?.altText.orEmpty())
            }
            "newSponsorEvent" -> ChatEvent.NewMember(
                id, at, author,
                level = snippet.newSponsorDetails?.memberLevelName.orEmpty(),
                isUpgrade = snippet.newSponsorDetails?.isUpgrade ?: false,
            )
            "memberMilestoneChatEvent" -> snippet.memberMilestoneChatDetails?.let {
                ChatEvent.MemberMilestone(id, at, author, it.memberLevelName, it.memberMonth, it.userComment)
            }
            "membershipGiftingEvent" -> snippet.membershipGiftingDetails?.let {
                ChatEvent.MembershipGift(id, at, author, it.giftMembershipsLevelName, it.giftMembershipsCount)
            }
            "giftMembershipReceivedEvent" -> ChatEvent.MembershipGiftReceived(
                id, at, author,
                level = snippet.giftMembershipReceivedDetails?.memberLevelName.orEmpty(),
                gifterChannelId = snippet.giftMembershipReceivedDetails?.gifterChannelId,
                giftEventId = snippet.giftMembershipReceivedDetails?.associatedMembershipGiftingMessageId,
            )
            "giftEvent" -> snippet.giftDetails?.let {
                ChatEvent.Gift(id, at, author, it.giftName, it.jewelsAmount, it.comboCount.coerceAtLeast(1), it.giftUrl?.ifEmpty { null }, it.altText)
            }
            "pollEvent" -> snippet.pollDetails?.let { poll ->
                ChatEvent.Poll(
                    id, at,
                    question = poll.metadata.questionText,
                    options = poll.metadata.options.map { PollOption(it.optionText, it.tally) },
                    isOpen = poll.status != "closed",
                )
            }
            "userBannedEvent" -> snippet.userBannedDetails?.let {
                ChatEvent.UserBanned(
                    id, at,
                    bannedChannelId = it.bannedUserDetails.channelId,
                    durationSec = if (it.banType == "temporary") it.banDurationSeconds ?: DEFAULT_TIMEOUT_SEC else null,
                )
            }
            // 廃止済み。終了は 403 の liveChatEnded で分かる。
            "chatEndedEvent", "fanFundingEvent" -> null
            // お知らせ（メンバー限定の開始・終了）と、YouTube が後から足した種類。知らない種類も、文があれば落とさずに見せる。
            else -> snippet.displayMessage?.ifEmpty { null }?.let { ChatEvent.Notice(id, at, it) }
        }
    }

    /** `banDurationSeconds` の既定。 */
    private const val DEFAULT_TIMEOUT_SEC = 300L

    @Serializable
    private data class Page(
        val nextPageToken: String? = null,
        val pollingIntervalMillis: Long? = null,
        val offlineAt: String? = null,
        val items: List<Item> = emptyList(),
        val activePollItem: Item? = null,
    )

    @Serializable
    private data class Item(val id: String, val snippet: Snippet, val authorDetails: Author? = null)

    @Serializable
    private data class Author(
        val channelId: String? = null,
        val displayName: String = "",
        val profileImageUrl: String? = null,
        val isVerified: Boolean = false,
        val isChatOwner: Boolean = false,
        val isChatSponsor: Boolean = false,
        val isChatModerator: Boolean = false,
    )

    @Serializable
    private data class Snippet(
        val type: String,
        val authorChannelId: String? = null,
        val publishedAt: String? = null,
        val displayMessage: String? = null,
        val textMessageDetails: TextDetails? = null,
        val superChatDetails: SuperChatDetails? = null,
        val superStickerDetails: SuperStickerDetails? = null,
        val newSponsorDetails: NewSponsorDetails? = null,
        val memberMilestoneChatDetails: MilestoneDetails? = null,
        val membershipGiftingDetails: GiftingDetails? = null,
        val giftMembershipReceivedDetails: GiftReceivedDetails? = null,
        val giftDetails: GiftDetails? = null,
        val pollDetails: PollDetails? = null,
        val userBannedDetails: BannedDetails? = null,
    )

    @Serializable
    private data class TextDetails(val messageText: String? = null)

    private interface Paid {
        val amountMicros: Long
        val currency: String
        val amountDisplayString: String
    }

    private fun Paid.amount() = ChatAmount(amountMicros, currency, amountDisplayString)

    @Serializable
    private data class SuperChatDetails(
        override val amountMicros: Long = 0,
        override val currency: String = "",
        override val amountDisplayString: String = "",
        val tier: Int = 1,
        val userComment: String = "",
    ) : Paid

    @Serializable
    private data class SuperStickerDetails(
        override val amountMicros: Long = 0,
        override val currency: String = "",
        override val amountDisplayString: String = "",
        val tier: Int = 1,
        val superStickerMetadata: Sticker? = null,
    ) : Paid

    @Serializable
    private data class Sticker(val stickerId: String = "", val altText: String = "")

    @Serializable
    private data class NewSponsorDetails(val memberLevelName: String = "", val isUpgrade: Boolean = false)

    @Serializable
    private data class MilestoneDetails(val memberLevelName: String = "", val memberMonth: Int = 0, val userComment: String = "")

    @Serializable
    private data class GiftingDetails(val giftMembershipsCount: Int = 0, val giftMembershipsLevelName: String = "")

    @Serializable
    private data class GiftReceivedDetails(
        val memberLevelName: String = "",
        val gifterChannelId: String? = null,
        val associatedMembershipGiftingMessageId: String? = null,
    )

    @Serializable
    private data class GiftDetails(
        val giftName: String = "",
        val jewelsAmount: Int = 0,
        val giftUrl: String? = null,
        val altText: String = "",
        val comboCount: Int = 1,
    )

    @Serializable
    private data class PollDetails(val metadata: PollMetadata = PollMetadata(), val status: String = "")

    @Serializable
    private data class PollMetadata(val questionText: String = "", val options: List<Option> = emptyList())

    @Serializable
    private data class Option(val optionText: String = "", val tally: Long? = null)

    @Serializable
    private data class BannedDetails(
        val bannedUserDetails: BannedUser,
        val banType: String = "",
        val banDurationSeconds: Long? = null,
    )

    @Serializable
    private data class BannedUser(val channelId: String)
}
