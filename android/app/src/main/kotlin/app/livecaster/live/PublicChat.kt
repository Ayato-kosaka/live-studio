package app.livecaster.live

import app.livecaster.core.chat.ChatPage
import app.livecaster.core.chat.ChatSource
import app.livecaster.core.chat.ChatSourceError
import app.livecaster.core.chat.ChatSourceException
import app.livecaster.core.youtube.PublicLive
import app.livecaster.core.youtube.PublicLiveLookup
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow

/** ログインなしで、公開の配信のコメントを読む（F-35）。読むだけで、送信・非表示・追放はできない。 */
interface PublicChat {
    /** 動画の URL か ID から探す。失敗は [app.livecaster.core.youtube.LiveApiException]。 */
    suspend fun find(urlOrId: String): PublicLive

    /** これから読むコメントを、ログインの代わりに API キーで読むか。[app.livecaster.core.chat.ChatHub.start] の前に決める。 */
    fun use(on: Boolean)
}

class KeyedPublicChat(private val lookup: PublicLiveLookup) : PublicChat {
    @Volatile
    var isUsed = false
        private set

    override suspend fun find(urlOrId: String): PublicLive = lookup.find(urlOrId)

    override fun use(on: Boolean) {
        isUsed = on
    }
}

/** 利用者のログインで読む口と、API キーで読む口のどちらかを、開くたびに選ぶ。コメントの窓口は1つのままで済む。 */
internal class SwitchingChatSource(
    override val kind: ChatSource.Kind,
    private val signedIn: ChatSource?,
    private val keyed: ChatSource?,
    private val useKey: () -> Boolean,
) : ChatSource {
    override fun open(liveChatId: String, pageToken: String?): Flow<ChatPage> =
        (if (useKey()) keyed else signedIn)?.open(liveChatId, pageToken) ?: flow { throw ChatSourceException(ChatSourceError.UNAUTHORIZED) }
}
