package app.livecaster.store

import app.livecaster.core.metrics.SessionInsights
import app.livecaster.core.metrics.SessionSummary
import app.livecaster.core.scene.Orientation
import kotlinx.serialization.Serializable

@Serializable
enum class Destination { ACCOUNT, STREAM_KEY }

/** 途中で落ちた配信。次に開いたときに「続きから」を出す。配信キーは入れない。 */
data class OpenSession(
    val sessionId: String,
    val startedAtEpochMs: Long,
    val destination: Destination,
    val orientation: Orientation,
    /** ログインして配信していたときの枠。配信キーでの配信では null。 */
    val broadcastId: String? = null,
    val title: String = "",
)

/**
 * 終わった配信のまとめ（F-14）。コメントと投稿者は入れない。
 *
 * 画面に見せる形で、保存の形ではない。[title]（YouTube から得たとき）・[watchUrl]・[leftOpenBroadcastId]・[insights]・視聴者数・
 * コメントの件数は、28日とログアウトで消える。
 */
data class Recap(
    val summary: SessionSummary,
    val title: String = "",
    val watchUrl: String? = null,
    /** 録画のファイル。端末の中の場所。 */
    val recordings: List<String> = emptyList(),
    /** 録画が途中で止まったとき true。 */
    val recordingInterrupted: Boolean = false,
    /** 終えるときに閉じられなかった配信枠。 */
    val leftOpenBroadcastId: String? = null,
    /** 視聴者数・コメント・投げ銭の移り変わり（F-34）。 */
    val insights: SessionInsights? = null,
) {
    val id: String get() = summary.header.sessionId

    /** YouTube から受け取ったものを除く。 */
    fun withoutYouTube() =
        copy(title = "", watchUrl = null, leftOpenBroadcastId = null, insights = null, summary = summary.copy(peakViewers = null, chatReceived = 0))
}
