package app.livecaster.core.scene

import app.livecaster.core.chat.ChatEvent

/** 映像に載せる、そのときどきの中身。場面（置き場所と見た目）とは別に渡す。場面を切り替えても中身は続く。 */
data class OverlayContent(
    val pinnedComment: ChatEvent? = null,
    /** いま鳴らす通知。続けて届いた分は、出し終わるまで app の側で順番待ちにする（捨てない）。 */
    val alert: ChatEvent.Support? = null,
)
