package app.livecaster.fakeyt

import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.youtube.IngestHealth
import app.livecaster.core.youtube.IngestStatus

/** 起こす失敗。[reason] は応答の `error.errors[].reason` に入れる。 */
enum class Fault(val httpStatus: Int, val reason: String) {
    SERVER_ERROR(503, "backendError"),
    UNAUTHORIZED(401, "authError"),
    RATE_LIMITED(403, "rateLimitExceeded"),
    QUOTA_EXCEEDED(403, "quotaExceeded"),
    CHAT_ENDED(403, "liveChatEnded"),
    PAGE_TOKEN_INVALID(400, "pageTokenInvalid"),
}

/**
 * 擬似 YouTube。配信枠・映像の入口・コメントの API を、端末やネットの外に出ずに試すための HTTP サーバー。
 * 映像は受けない（送信の試験は本物の RTMP 受信サーバーで行う。仕様7章）。
 *
 * 実装が守ること:
 * - 127.0.0.1 の空いているポートだけで待つ。パスと JSON の形は本物の API と同じにし、アプリは接続先を差し替えるだけで使える
 * - コメントの streamList は、届いた分から少しずつ返し、[streamSeconds] 秒で閉じる。続きは nextPageToken から
 * - list は `pollingIntervalMillis` を返し、それより速く読まれたら `rateLimitExceeded` で断る
 * - pageToken が無い要求には、直近75件までを返す（本物と同じ。重複を除く試験になる）
 * - 1回の要求ごとに、本物と同じ単位を [unitsUsed] に足す。失敗させた要求も数える
 */
interface FakeYouTube : AutoCloseable {
    /** 例 `http://127.0.0.1:41234`。 */
    val baseUrl: String

    val streamSeconds: Int

    val unitsUsed: Int

    /** 受け付ける認可。これ以外は 401 で断る。 */
    val validAccessToken: String

    fun start()

    /** 進行中の配信枠を1つ用意し、その liveChatId を返す。 */
    fun addLiveBroadcast(id: String, title: String): String

    /** 映像が届いた・途切れたことにする。 */
    fun setIngest(streamId: String, status: IngestStatus, health: IngestHealth = IngestHealth.GOOD)

    fun post(liveChatId: String, events: List<ChatEvent>)

    /** 次の [times] 回の要求を [fault] で断る。[pathContains] を書けば、その語を含むパスだけ。 */
    fun failNext(fault: Fault, times: Int = 1, pathContains: String? = null)

    /** 開いているコメントの接続を、途中で切る（回線断の試験）。 */
    fun dropConnections()
}
