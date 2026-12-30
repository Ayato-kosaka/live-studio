package app.livecaster.live

import app.livecaster.core.Clock
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.chat.ChatHub
import app.livecaster.core.youtube.LiveApi
import app.livecaster.core.youtube.LiveApiException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

val ChatEvent.authorOrNull: ChatAuthor?
    get() = when (this) {
        is ChatEvent.Text -> author
        is ChatEvent.Support -> author
        is ChatEvent.Poll, is ChatEvent.Deleted, is ChatEvent.UserBanned, is ChatEvent.Notice -> null
    }

/** 書き込みを止めている人。[untilEpochMs] が null なら解除するまで。 */
data class Restriction(val author: ChatAuthor, val banId: String, val untilEpochMs: Long?)

/** コメントの送信と、投稿者の管理（F-10）。止めた人の一覧は配信のあいだだけメモリに持ち、保存しない（仕様8章）。 */
class Moderation(private val api: LiveApi, private val hub: ChatHub, private val clock: Clock) {
    private val list = MutableStateFlow<List<Restriction>>(emptyList())
    val restrictions: StateFlow<List<Restriction>> = list.asStateFlow()

    /** どれも、できたら true。 */
    suspend fun send(chatId: String, text: String): Boolean = attempt { api.sendChat(chatId, text) }

    suspend fun delete(event: ChatEvent): Boolean = attempt {
        api.deleteChat(event.id)
        hub.removeLocally(event.id)
    }

    suspend fun restrict(chatId: String, author: ChatAuthor, durationSec: Long?): Boolean = attempt {
        val id = api.ban(chatId, author.channelId, durationSec)
        if (durationSec == null) {
            hub.removeAuthorLocally(author.channelId)
        } else {
            // 一時停止は明けたら読めないといけないので、いま出ている分だけを消す。
            hub.display.value.events.filter { it.authorOrNull?.channelId == author.channelId }.forEach { hub.removeLocally(it.id) }
        }
        val until = durationSec?.let { clock.epochMs() + it * 1_000 }
        list.update { all -> listOf(Restriction(author, id, until)) + all.filter { it.author.channelId != author.channelId } }
    }

    suspend fun release(restriction: Restriction): Boolean = attempt {
        api.unban(restriction.banId)
        list.update { it - restriction }
    }

    /** 時間の過ぎた一時停止を一覧から外す。 */
    fun dropExpired() {
        val now = clock.epochMs()
        list.update { all -> if (all.any { it.isOver(now) }) all.filterNot { it.isOver(now) } else all }
    }

    private fun Restriction.isOver(now: Long) = untilEpochMs != null && untilEpochMs <= now

    fun clear() {
        list.value = emptyList()
    }

    private suspend fun attempt(action: suspend () -> Unit): Boolean = try {
        action()
        true
    } catch (_: LiveApiException) {
        false
    }
}
