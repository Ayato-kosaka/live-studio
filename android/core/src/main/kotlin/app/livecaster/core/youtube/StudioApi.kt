package app.livecaster.core.youtube

import kotlinx.serialization.Serializable

/**
 * 配信を始めて終えるのに要る操作（[LiveApi]）のほかの、枠の設定・広告・管理者・数。
 * どれも、失敗しても配信に影響しない。使う側は、失敗を知らせるだけで先へ進む。
 *
 * 守ることは [LiveApi] と同じ（割り当ての記録・401 のやり直し・失敗は [LiveApiException] だけ・秘密を文に入れない）。
 */
interface StudioApi : BroadcastSetupApi, AdsApi, ModeratorApi, StatisticsApi

/** 見ている人に届くまでの速さ。始まった後は変えられない。 */
enum class Latency {
    /** 画質を優先する。 */
    NORMAL,
    LOW,

    /** 会話向き。1080p まで。 */
    ULTRA_LOW,
}

/** 枠の設定（題・公開範囲・子ども向けかどうかを除く）。次の配信へそのまま引き継ぐ（F-31）。 */
@Serializable
data class BroadcastSetup(
    val description: String = "",
    /** [BroadcastSetupApi.categories] の ID。null なら YouTube の既定。 */
    val categoryId: String? = null,
    val latency: Latency = Latency.NORMAL,
    /** 見ている人が、配信中に止める・さかのぼることを許すか。 */
    val dvr: Boolean = true,
) {
    init {
        require(description.length <= MAX_DESCRIPTION) { "説明は${MAX_DESCRIPTION}字まで" }
    }

    /** 作りたての枠から変えるところがあるか。無ければ要求を送らない。 */
    val changesPlayback: Boolean get() = latency != Latency.NORMAL || !dvr

    companion object {
        const val MAX_DESCRIPTION = 5_000
    }
}

data class VideoCategory(val id: String, val title: String)

/** サムネイルの絵。JPEG か PNG。 */
class ThumbnailImage(val bytes: ByteArray, val contentType: String = "image/jpeg") {
    init {
        require(contentType == "image/jpeg" || contentType == "image/png") { "JPEG か PNG" }
        require(bytes.size in 4..MAX_BYTES) { "サムネイルは2MBまで" }
    }

    companion object {
        /** 公式の上限は種類で違う（映画だけ 2 MiB、ほかは 50 MiB）。携帯の回線で送るので、小さいほうにそろえる。 */
        const val MAX_BYTES = 2 * 1024 * 1024
    }
}

interface BroadcastSetupApi {
    /** その国で選べる分類。[language] は `ja` など。 */
    suspend fun categories(region: String, language: String): List<VideoCategory>

    /** 説明と分類を変える。配信中でもよい。 */
    suspend fun applyDetails(broadcastId: String, description: String, categoryId: String?)

    /** 遅延と巻き戻しを変える。遅延は、映像を送り始める前に呼ぶ。 */
    suspend fun applyPlayback(broadcastId: String, latency: Latency, dvr: Boolean)

    /** 1回50単位。電話番号の確認が済んでいないチャンネルは [LiveApiError.FORBIDDEN]。 */
    suspend fun setThumbnail(broadcastId: String, image: ThumbnailImage)

    /** 予約を取り消す。始まった・終わった枠は消せない。もう無ければ、できたことにする。 */
    suspend fun deleteBroadcast(broadcastId: String)
}

/** 自動で入る広告。 */
sealed interface AdSchedule {
    data object Off : AdSchedule

    /** 決めた間隔で入れる。YouTube が6分きざみに切り下げる。 */
    data class Every(val seconds: Int) : AdSchedule {
        init {
            require(seconds in MIN_SEC..MAX_SEC) { "間隔は6〜60分" }
        }

        companion object {
            const val MIN_SEC = 360
            const val MAX_SEC = 3_600
        }
    }

    /** YouTube が決める（Studio で選んだもの）。 */
    data object ByYouTube : AdSchedule
}

/** [on] が false なら、この枠は広告を切ってある。アプリからは入れも切りもしない（Studio で変える）。 */
data class AdStatus(val on: Boolean, val schedule: AdSchedule)

interface AdsApi {
    /** 広告を使えるチャンネル・配信でなければ null。画面は、null のとき広告の項目を出さない。 */
    suspend fun ads(broadcastId: String): AdStatus?

    /** いま広告を入れる。長さは YouTube が決める。配信中だけ。 */
    suspend fun insertAd(broadcastId: String)

    /**
     * 自動で入れる間隔を変える。[AdSchedule.ByYouTube] は渡せない。
     * 収益化の入切は変えない。切ってある枠では [LiveApiError.INVALID_TRANSITION]。
     */
    suspend fun setAdSchedule(broadcastId: String, schedule: AdSchedule): AdStatus
}

/** [id] は [ModeratorApi.removeModerator] に渡すもの（チャンネルの ID ではない）。 */
data class Moderator(val id: String, val channelId: String, val name: String)

/** チャットの管理者。任命と解除は、そのチャンネルの全部の配信に効く。 */
interface ModeratorApi {
    /** 1回50単位。Studio で任命した上位の管理者（managing moderator）は入らない。 */
    suspend fun moderators(liveChatId: String): List<Moderator>

    /** 1回200単位。もう管理者なら、そのまま返す。 */
    suspend fun addModerator(liveChatId: String, channelId: String): Moderator

    /** 1回200単位。 */
    suspend fun removeModerator(moderatorId: String)
}

/** 分からない・隠している数は null。0 とは分ける。 */
data class LiveStatistics(val viewers: Long?, val likes: Long?)

interface StatisticsApi {
    /** 同時視聴者数と高評価。1回1単位。 */
    suspend fun statistics(broadcastId: String): LiveStatistics

    /** 終えた配信。新しい順に50件まで。 */
    suspend fun pastBroadcasts(): List<Broadcast>
}
