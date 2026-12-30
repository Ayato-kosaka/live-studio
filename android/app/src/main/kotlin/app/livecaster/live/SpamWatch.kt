package app.livecaster.live

import app.livecaster.core.chat.ChatBatch
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.chat.SpamDetector
import app.livecaster.core.chat.SpamSuspect
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/**
 * 迷惑かもしれないコメントを挙げる（F-10「スパムの整理」）。挙げるだけで、消すのも追放するのも配信者が決める。
 * 配信中だけメモリに持つ。
 */
class SpamWatch {
    private var detector = SpamDetector()
    private val list = MutableStateFlow<List<SpamSuspect>>(emptyList())

    /** 新しい順。 */
    val suspects: StateFlow<List<SpamSuspect>> = list.asStateFlow()

    private var hidden: Set<String> = emptySet()

    /** 隠している人（F-10）の分は挙げない。 */
    fun hide(channelIds: Set<String>) = synchronized(this) {
        hidden = channelIds
        if (channelIds.isNotEmpty()) list.update { all -> all.filterNot { it.event.author.channelId in channelIds } }
    }

    /** 届いた順に、1つの受け手から渡す。 */
    fun accept(batch: ChatBatch) = synchronized(this) {
        val found = batch.events.mapNotNull { if (it is ChatEvent.Text) detector.check(it) else null }
        val gone = batch.events.mapNotNullTo(HashSet()) { (it as? ChatEvent.Deleted)?.id }
        val banned = batch.events.mapNotNullTo(HashSet()) { (it as? ChatEvent.UserBanned)?.bannedChannelId }
        if (found.isEmpty() && gone.isEmpty() && banned.isEmpty()) return@synchronized
        list.update { before ->
            (found.asReversed() + before).filterNot { it.event.id in gone || it.event.author.channelId in banned || it.event.author.channelId in hidden }.take(MAX)
        }
    }

    fun dismiss(event: ChatEvent.Text) = list.update { all -> all.filterNot { it.event.id == event.id } }

    fun clear() = synchronized(this) {
        detector = SpamDetector()
        list.value = emptyList()
    }

    private companion object {
        /** 荒らしが続いても、手で見られる数に収める。 */
        const val MAX = 200
    }
}
