package app.livecaster.core.scene

import app.livecaster.core.chat.ChatEvent
import kotlinx.serialization.Serializable

/** 映像に載せる、そのときどきの中身。場面（置き場所と見た目）とは別に渡す。場面を切り替えても中身は続く。 */
data class OverlayContent(
    val pinnedComment: ChatEvent? = null,
    /** いま鳴らす通知。続けて届いた分は、出し終わるまで app の側で順番待ちにする（捨てない）。 */
    val alert: ChatEvent.Support? = null,
    /** 重ねて流すコメント（[Layer.Comments]）。古い順で、[SceneCodec.MAX_COMMENTS] 件まで。場面に置いていないときは空のまま渡す。 */
    val comments: List<ChatEvent> = emptyList(),
    /** いま出す字幕（[Layer.Captions]）。話していないときは null。 */
    val caption: String? = null,
    val reaction: Reaction? = null,
)

/** 1回押して出す、感情の効果（F-25）。 */
@Serializable
enum class ReactionKind { LAUGH, SURPRISE, LOVE, SAD, ANGRY, CLAP, CHEER, THANKS }

/** [id] は押すたびに増やす。同じ種類を続けて押しても、2回目として出せるように。 */
data class Reaction(val id: Long, val kind: ReactionKind)
