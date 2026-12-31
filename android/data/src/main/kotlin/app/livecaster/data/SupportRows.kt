package app.livecaster.data

import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.data.db.SupportRow

/** `support_event.kind`。両 OS で同じ字。 */
internal enum class SupportKind {
    SUPER_CHAT,
    SUPER_STICKER,
    GIFT,
    NEW_MEMBER,

    /** メンバーの段の引き上げ。加入の人数には数えない。 */
    MEMBER_UPGRADE,
    MILESTONE,
    MEMBERSHIP_GIFT,
}

/**
 * 1件を行にする。贈られた側（[ChatEvent.MembershipGiftReceived]）は null で、保存しない
 * （贈った側の1行に人数が入っていて、人数ぶん届くと行ばかりが増えるため）。
 */
internal fun ChatEvent.Support.toRow(sessionId: String, broadcastId: String): SupportRow? {
    fun row(kind: SupportKind, message: String? = null, amount: ChatAmount? = null, tier: Int? = null, item: String? = null) = SupportRow(
        supportId = id,
        sessionId = sessionId,
        broadcastId = broadcastId,
        kind = kind.name,
        publishedAtMs = publishedAtMs,
        authorChannelId = author.channelId,
        authorName = author.displayName,
        message = message?.takeIf(String::isNotEmpty),
        amountMicros = amount?.micros,
        currency = amount?.currency,
        amountDisplay = amount?.display,
        tier = tier?.toLong(),
        itemName = item?.takeIf(String::isNotEmpty),
    )
    return when (this) {
        is ChatEvent.SuperChat -> row(SupportKind.SUPER_CHAT, text, amount, tier)
        is ChatEvent.SuperSticker -> row(SupportKind.SUPER_STICKER, amount = amount, tier = tier, item = altText)
        is ChatEvent.Gift -> row(SupportKind.GIFT, item = name).copy(jewels = jewels.toLong(), comboCount = comboCount.coerceAtLeast(1).toLong())
        is ChatEvent.NewMember -> row(if (isUpgrade) SupportKind.MEMBER_UPGRADE else SupportKind.NEW_MEMBER, item = level)
        is ChatEvent.MemberMilestone -> row(SupportKind.MILESTONE, text, item = level).copy(months = months.toLong())
        is ChatEvent.MembershipGift -> row(SupportKind.MEMBERSHIP_GIFT, item = level).copy(giftCount = count.toLong())
        is ChatEvent.MembershipGiftReceived -> null
    }
}

/** 行から戻す。絵の URL とバッジは保存していないので、戻らない。知らない種類（新しい版が足したもの）は null。 */
internal fun SupportRow.toEvent(): ChatEvent.Support? {
    val author = ChatAuthor(authorChannelId.orEmpty(), authorName.orEmpty())
    val amount = ChatAmount(amountMicros ?: 0, currency.orEmpty(), amountDisplay.orEmpty())
    val level = itemName.orEmpty()
    return when (SupportKind.entries.firstOrNull { it.name == kind }) {
        SupportKind.SUPER_CHAT -> ChatEvent.SuperChat(supportId, publishedAtMs, author, amount, tier?.toInt() ?: 0, message.orEmpty())
        SupportKind.SUPER_STICKER -> ChatEvent.SuperSticker(supportId, publishedAtMs, author, amount, tier?.toInt() ?: 0, stickerId = "", altText = level)
        SupportKind.GIFT -> ChatEvent.Gift(supportId, publishedAtMs, author, level, jewels?.toInt() ?: 0, comboCount?.toInt() ?: 1)
        SupportKind.NEW_MEMBER -> ChatEvent.NewMember(supportId, publishedAtMs, author, level)
        SupportKind.MEMBER_UPGRADE -> ChatEvent.NewMember(supportId, publishedAtMs, author, level, isUpgrade = true)
        SupportKind.MILESTONE -> ChatEvent.MemberMilestone(supportId, publishedAtMs, author, level, months?.toInt() ?: 0, message.orEmpty())
        SupportKind.MEMBERSHIP_GIFT -> ChatEvent.MembershipGift(supportId, publishedAtMs, author, level, giftCount?.toInt() ?: 0)
        null -> null
    }
}
