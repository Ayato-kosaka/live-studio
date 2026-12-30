package app.livecaster.core.chat

import kotlinx.coroutines.flow.Flow

/** API の応答1つぶん。 */
data class ChatPage(
    /** 古い順。 */
    val events: List<ChatEvent>,
    /** 次に開くときに渡す続きの位置。null なら続きが無く、先頭から開き直す（そのとき直近75件ほどが再び届く）。 */
    val nextPageToken: String?,
    /** `list` だけが返す、次に読むまでの最短の間隔。これより速く読むと拒まれる。`streamList` では null。 */
    val pollingIntervalMs: Long? = null,
    /** 配信が終わっていれば、その時刻（壁時計のミリ秒）。 */
    val offlineAtMs: Long? = null,
)

/**
 * コメントの取得口。YouTube への要求1回ぶんだけを受け持ち、くり返し・重複の除去・割り当ての計算はしない（それは [ChatHub]）。
 *
 * 実装は2つ: `liveChatMessages.streamList`（[Kind.STREAM]）と `liveChatMessages.list`（[Kind.POLL]）。
 */
interface ChatSource {
    enum class Kind { STREAM, POLL }

    val kind: Kind

    /**
     * 1回だけ開く。**1回の collect が API の要求1回**で、割り当て5単位にあたる。
     *
     * - [Kind.STREAM]: 応答が届くたびに [ChatPage] を流し、サーバーが閉じたら（約10秒）正常に完了する。閉じたのは失敗ではない
     * - [Kind.POLL]: [ChatPage] を1つ流して完了する
     * - 失敗は [ChatSourceException] で投げる。collect を取り消したら、接続を速やかに閉じる
     *
     * [pageToken] は直前の [ChatPage.nextPageToken]。最初と、[ChatSourceError.PAGE_TOKEN_INVALID] の後は null。
     */
    fun open(liveChatId: String, pageToken: String?): Flow<ChatPage>
}

enum class ChatSourceError {
    /** 回線断・時間切れ・サーバー側の一時的な失敗。間を空けて開き直す。 */
    TRANSIENT,

    /** 読む間隔が速すぎる。間隔を延ばして続ける。 */
    RATE_LIMITED,

    /** 1日の割り当てを使い切った。日付が変わるまで止めて知らせる。 */
    QUOTA_EXCEEDED,

    /** 認可が無い・切れた。[app.livecaster.core.youtube.AuthSession] で取り直して1回だけ開き直す。 */
    UNAUTHORIZED,

    /** 読む権限が無い、またはチャットが無効。開き直しても変わらない。 */
    FORBIDDEN,

    /** 続きの位置が無効。先頭から開き直す。 */
    PAGE_TOKEN_INVALID,

    /** チャットが終わった（YouTube は終了を出来事ではなく 403 `liveChatEnded` で知らせる）。 */
    CHAT_ENDED,

    /** この取得口が使えない（例: 接続の方式が通らない回線）。もう一方の取得口に切り替える。 */
    UNSUPPORTED,
}

class ChatSourceException(
    val error: ChatSourceError,
    /** サーバーが待ち時間を指定したとき（`Retry-After`）。 */
    val retryAfterMs: Long? = null,
    message: String? = null,
    cause: Throwable? = null,
) : Exception(message ?: error.name, cause)
