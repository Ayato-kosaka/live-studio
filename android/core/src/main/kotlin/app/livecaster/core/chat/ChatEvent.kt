package app.livecaster.core.chat

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** 投稿した人。普通のコメントの分は配信中だけ持つ。保存するのは投げ銭・加入の名前だけで、28日で消す（仕様8章）。 */
@Serializable
data class ChatAuthor(
    val channelId: String,
    val displayName: String,
    val avatarUrl: String? = null,
    val isOwner: Boolean = false,
    val isModerator: Boolean = false,
    val isMember: Boolean = false,
    val isVerified: Boolean = false,
)

/**
 * 投げ銭の額。[micros] は通貨の 100万分の1（1,750,000 = 1.75）。
 * 画面に出すのは YouTube が返した [display]。[micros] どうしの足し算は、[currency] が同じときだけ。
 */
@Serializable
data class ChatAmount(
    val micros: Long,
    val currency: String,
    val display: String,
)

/**
 * コメント欄に流れる出来事1件。YouTube の `liveChatMessage` をアプリの言葉に直したもの。
 *
 * - [id] は YouTube が付けた ID
 * - [publishedAtMs] は投稿時刻（壁時計のミリ秒）
 * - [dedupeKey] が同じものは1件として扱う。ふつうは [id] と同じだが、2つだけ違う:
 *   [Gift] は連打のあいだ同じ ID のまま回数だけ増えて届き、[Deleted] は消された元の ID で届く。
 *   どちらも ID だけで除くと、取りこぼしになる。
 */
@Serializable
sealed interface ChatEvent {
    val id: String
    val publishedAtMs: Long
    val dedupeKey: String get() = id

    /** 間引いてはいけない出来事（投げ銭・メンバー加入）。画面の間引きは効かせず、一覧に残す数も普通のコメントとは別に数える。 */
    @Serializable
    sealed interface Support : ChatEvent {
        val author: ChatAuthor
    }

    @Serializable
    @SerialName("text")
    data class Text(
        override val id: String,
        override val publishedAtMs: Long,
        val author: ChatAuthor,
        val text: String,
    ) : ChatEvent

    @Serializable
    @SerialName("superChat")
    data class SuperChat(
        override val id: String,
        override val publishedAtMs: Long,
        override val author: ChatAuthor,
        val amount: ChatAmount,
        /** YouTube の段。額が大きいほど大きい。 */
        val tier: Int,
        val text: String = "",
    ) : Support

    @Serializable
    @SerialName("superSticker")
    data class SuperSticker(
        override val id: String,
        override val publishedAtMs: Long,
        override val author: ChatAuthor,
        val amount: ChatAmount,
        val tier: Int,
        val stickerId: String,
        val altText: String = "",
    ) : Support

    /** メンバー加入、または段の引き上げ（[isUpgrade]）。 */
    @Serializable
    @SerialName("newMember")
    data class NewMember(
        override val id: String,
        override val publishedAtMs: Long,
        override val author: ChatAuthor,
        val level: String = "",
        val isUpgrade: Boolean = false,
    ) : Support

    /** メンバー継続の節目。 */
    @Serializable
    @SerialName("memberMilestone")
    data class MemberMilestone(
        override val id: String,
        override val publishedAtMs: Long,
        override val author: ChatAuthor,
        val level: String = "",
        val months: Int,
        val text: String = "",
    ) : Support

    /** メンバーシップを他の人に贈った。[author] は贈った人。 */
    @Serializable
    @SerialName("membershipGift")
    data class MembershipGift(
        override val id: String,
        override val publishedAtMs: Long,
        override val author: ChatAuthor,
        val level: String = "",
        val count: Int,
    ) : Support

    /** 贈られたメンバーシップを受け取った。[author] は受け取った人。 */
    @Serializable
    @SerialName("membershipGiftReceived")
    data class MembershipGiftReceived(
        override val id: String,
        override val publishedAtMs: Long,
        override val author: ChatAuthor,
        val level: String = "",
        val gifterChannelId: String? = null,
        /** 対になる [MembershipGift] の ID。贈った側の通知と二重に鳴らさないために使う。 */
        val giftEventId: String? = null,
    ) : Support

    /** ジュエルで贈るギフト。連打は同じ [id] のまま [comboCount] が増えて届く。 */
    @Serializable
    @SerialName("gift")
    data class Gift(
        override val id: String,
        override val publishedAtMs: Long,
        override val author: ChatAuthor,
        val name: String,
        val jewels: Int,
        val comboCount: Int = 1,
        val imageUrl: String? = null,
        val altText: String = "",
    ) : Support {
        override val dedupeKey: String get() = "$id#$comboCount"
    }

    /** 投票の開始・終了。票は配信者の認可で読んだときだけ入る。 */
    @Serializable
    @SerialName("poll")
    data class Poll(
        override val id: String,
        override val publishedAtMs: Long,
        val question: String,
        val options: List<PollOption>,
        val isOpen: Boolean,
    ) : ChatEvent {
        override val dedupeKey: String get() = "$id#${if (isOpen) "open" else "closed"}"
    }

    /** [id] のコメントが消された。[id] は消された元のコメントの ID。表示・固定からも消す。 */
    @Serializable
    @SerialName("deleted")
    data class Deleted(
        override val id: String,
        override val publishedAtMs: Long,
    ) : ChatEvent {
        override val dedupeKey: String get() = "$id#deleted"
    }

    /** 追放・一時停止。[bannedChannelId] のコメントを表示・固定からも消す。[durationSec] が null なら恒久。 */
    @Serializable
    @SerialName("userBanned")
    data class UserBanned(
        override val id: String,
        override val publishedAtMs: Long,
        val bannedChannelId: String,
        val durationSec: Long? = null,
    ) : ChatEvent

    /** YouTube からのお知らせ（メンバー限定の開始・終了）。[text] は表示用の文。 */
    @Serializable
    @SerialName("notice")
    data class Notice(
        override val id: String,
        override val publishedAtMs: Long,
        val text: String,
    ) : ChatEvent
}

@Serializable
data class PollOption(val text: String, val tally: Long? = null)
