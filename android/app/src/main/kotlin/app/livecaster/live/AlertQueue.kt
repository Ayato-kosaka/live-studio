package app.livecaster.live

import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.scene.Layer
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * 投げ銭・メンバー加入の通知の順番待ち。届いた順に1件ずつ出し、捨てない。
 *
 * [layer] は、いま使っている場面の通知の置き場所。置いていなければ、映像には出さずに次へ進む
 * （あとで場面を替えたときに、古い通知がまとめて鳴らないように）。
 */
class AlertQueue(
    /** 順番が来た。鳴らす前に呼び、この場面では鳴らさないと決めたときにも呼ぶ。 */
    private val onTurn: (ChatEvent.Support) -> Unit = {},
    private val layer: () -> Layer.Alert?,
) {
    private val waiting = Channel<ChatEvent.Support>(Channel.UNLIMITED)
    private val shownGifts = ArrayDeque<String>()
    private val now = MutableStateFlow<ChatEvent.Support?>(null)

    val current: StateFlow<ChatEvent.Support?> = now.asStateFlow()

    fun offer(events: List<ChatEvent>) {
        events.forEach { if (it is ChatEvent.Support) waiting.trySend(it) }
    }

    /** 前の回に知らせた、メンバーシップの贈り物。受け取った側を鳴らさないために覚える。 */
    fun remember(events: List<ChatEvent.Support>) = events.forEach { if (it is ChatEvent.MembershipGift) remember(it) }

    private fun remember(gift: ChatEvent.MembershipGift) {
        shownGifts.addLast(gift.id)
        if (shownGifts.size > REMEMBERED_GIFTS) shownGifts.removeFirst()
    }

    /** 1回の配信のあいだ続ける。終わったら残りを捨てる（次の配信で、前の配信の投げ銭が出ないように）。 */
    suspend fun run() {
        try {
            for (event in waiting) {
                onTurn(event)
                val target = layer() ?: continue
                if (!target.wants(event)) continue
                now.value = event
                delay(target.durationMs)
                now.value = null
                delay(GAP_MS)
            }
        } finally {
            now.value = null
            var left = true
            while (left) left = waiting.tryReceive().isSuccess
            shownGifts.clear()
        }
    }

    private fun Layer.Alert.wants(event: ChatEvent.Support): Boolean = visible && when (event) {
        is ChatEvent.SuperChat -> event.tier >= minTier
        is ChatEvent.SuperSticker -> event.tier >= minTier
        is ChatEvent.Gift -> true
        is ChatEvent.NewMember, is ChatEvent.MemberMilestone -> showMembers
        is ChatEvent.MembershipGift -> {
            remember(event)
            showMembers
        }
        // 贈った側の通知が出ていれば、受け取った側（人数ぶん届く）は鳴らさない。
        is ChatEvent.MembershipGiftReceived -> showMembers && event.giftEventId !in shownGifts
    }

    private companion object {
        /** 続けて出すときに、次の1件だと分かる間。 */
        const val GAP_MS = 400L
        const val REMEMBERED_GIFTS = 100
    }
}
