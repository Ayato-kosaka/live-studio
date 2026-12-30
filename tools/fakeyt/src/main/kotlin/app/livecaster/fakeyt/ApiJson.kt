package app.livecaster.fakeyt

import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import kotlinx.serialization.json.addJsonObject
import java.time.Instant

/** 出来事を、YouTube の `liveChatMessage` の形にする。読む側（core の ChatApiCodec）とは別に書き、互いの間違いを見つけられるようにする。 */
internal object ApiJson {
    fun message(event: ChatEvent, liveChatId: String, ownerChannelId: String): JsonObject = buildJsonObject {
        val author = when (event) {
            is ChatEvent.Text -> event.author
            is ChatEvent.Support -> event.author
            is ChatEvent.Deleted -> null
            else -> ChatAuthor(ownerChannelId, "見本の配信者", isOwner = true)
        }
        put("kind", "youtube#liveChatMessage")
        put("etag", "etag")
        put("id", event.id)
        putJsonObject("snippet") {
            put("type", type(event))
            put("liveChatId", liveChatId)
            author?.let { put("authorChannelId", it.channelId) }
            put("publishedAt", Instant.ofEpochMilli(event.publishedAtMs).toString())
            if (event !is ChatEvent.Deleted) put("hasDisplayContent", true)
            details(event)
        }
        author?.let { putAuthor(it) }
    }

    private fun type(event: ChatEvent): String = when (event) {
        is ChatEvent.Text -> "textMessageEvent"
        is ChatEvent.SuperChat -> "superChatEvent"
        is ChatEvent.SuperSticker -> "superStickerEvent"
        is ChatEvent.NewMember -> "newSponsorEvent"
        is ChatEvent.MemberMilestone -> "memberMilestoneChatEvent"
        is ChatEvent.MembershipGift -> "membershipGiftingEvent"
        is ChatEvent.MembershipGiftReceived -> "giftMembershipReceivedEvent"
        is ChatEvent.Gift -> "giftEvent"
        is ChatEvent.Poll -> "pollEvent"
        is ChatEvent.Deleted -> "tombstone"
        is ChatEvent.UserBanned -> "userBannedEvent"
        is ChatEvent.Notice -> "sponsorOnlyModeStartedEvent"
    }

    private fun JsonObjectBuilder.details(event: ChatEvent) {
        when (event) {
            is ChatEvent.Text -> {
                put("displayMessage", event.text)
                putJsonObject("textMessageDetails") { put("messageText", event.text) }
            }
            is ChatEvent.SuperChat -> putJsonObject("superChatDetails") {
                amount(event.amount)
                put("tier", event.tier)
                if (event.text.isNotEmpty()) put("userComment", event.text)
            }
            is ChatEvent.SuperSticker -> putJsonObject("superStickerDetails") {
                amount(event.amount)
                put("tier", event.tier)
                putJsonObject("superStickerMetadata") {
                    put("stickerId", event.stickerId)
                    put("altText", event.altText)
                }
            }
            is ChatEvent.NewMember -> putJsonObject("newSponsorDetails") {
                put("memberLevelName", event.level)
                if (event.isUpgrade) put("isUpgrade", true)
            }
            is ChatEvent.MemberMilestone -> putJsonObject("memberMilestoneChatDetails") {
                put("memberLevelName", event.level)
                put("memberMonth", event.months)
                put("userComment", event.text)
            }
            is ChatEvent.MembershipGift -> putJsonObject("membershipGiftingDetails") {
                put("giftMembershipsCount", event.count)
                put("giftMembershipsLevelName", event.level)
            }
            is ChatEvent.MembershipGiftReceived -> putJsonObject("giftMembershipReceivedDetails") {
                put("memberLevelName", event.level)
                event.gifterChannelId?.let { put("gifterChannelId", it) }
                event.giftEventId?.let { put("associatedMembershipGiftingMessageId", it) }
            }
            is ChatEvent.Gift -> putJsonObject("giftDetails") {
                put("giftName", event.name)
                put("jewelsAmount", event.jewels)
                put("comboCount", event.comboCount)
                put("altText", event.altText)
                event.imageUrl?.let { put("giftUrl", it) }
            }
            is ChatEvent.Poll -> putJsonObject("pollDetails") {
                putJsonObject("metadata") {
                    put("questionText", event.question)
                    putJsonArray("options") {
                        event.options.forEach { option ->
                            addJsonObject {
                                put("optionText", option.text)
                                option.tally?.let { put("tally", it.toString()) }
                            }
                        }
                    }
                }
                put("status", if (event.isOpen) "active" else "closed")
            }
            is ChatEvent.UserBanned -> putJsonObject("userBannedDetails") {
                putJsonObject("bannedUserDetails") { put("channelId", event.bannedChannelId) }
                put("banType", if (event.durationSec == null) "permanent" else "temporary")
                event.durationSec?.let { put("banDurationSeconds", it.toString()) }
            }
            is ChatEvent.Notice -> put("displayMessage", event.text)
            is ChatEvent.Deleted -> Unit
        }
    }

    private fun JsonObjectBuilder.amount(amount: ChatAmount) {
        put("amountMicros", amount.micros.toString())
        put("currency", amount.currency)
        put("amountDisplayString", amount.display)
    }

    private fun JsonObjectBuilder.putAuthor(author: ChatAuthor) {
        putJsonObject("authorDetails") {
            put("channelId", author.channelId)
            put("channelUrl", "http://www.youtube.com/channel/${author.channelId}")
            put("displayName", author.displayName)
            put("profileImageUrl", author.avatarUrl ?: "https://example.invalid/${author.channelId}.png")
            put("isVerified", author.isVerified)
            put("isChatOwner", author.isOwner)
            put("isChatSponsor", author.isMember)
            put("isChatModerator", author.isModerator)
        }
    }

    fun error(status: Int, reason: String): String = buildJsonObject {
        putJsonObject("error") {
            put("code", status)
            put("message", "fake: $reason")
            putJsonArray("errors") {
                addJsonObject {
                    put("message", "fake: $reason")
                    put("domain", "youtube.fake")
                    // 鍵の誤りだけは、本物では details に本当の理由が入る。
                    put("reason", if (reason == "API_KEY_INVALID") "badRequest" else reason)
                }
            }
            if (reason == "API_KEY_INVALID") putJsonArray("details") { addJsonObject { put("reason", reason) } }
        }
    }.toString()
}
