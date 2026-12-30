package app.livecaster.core.youtube

enum class Privacy { PUBLIC, UNLISTED, PRIVATE }

/** YouTube の `lifeCycleStatus`。 */
enum class BroadcastStatus {
    CREATED,
    READY,
    TEST_STARTING,
    TESTING,
    LIVE_STARTING,
    LIVE,
    COMPLETE,
    REVOKED,
}

data class MyChannel(val id: String, val title: String, val avatarUrl: String? = null)

/** 配信枠。 */
data class Broadcast(
    val id: String,
    val title: String,
    val privacy: Privacy,
    val status: BroadcastStatus,
    /** 結ばれている映像の入口。まだ無ければ null。 */
    val boundStreamId: String? = null,
    val liveChatId: String? = null,
    val scheduledStartMs: Long? = null,
    val actualStartMs: Long? = null,
    /** true だと、映像が途切れたときに YouTube が配信を終える。続きから配信（F-03）では必ず false にする。 */
    val autoStop: Boolean = false,
) {
    val watchUrl: String get() = "https://www.youtube.com/watch?v=$id"
}

data class NewBroadcast(
    val title: String,
    val privacy: Privacy,
    val madeForKids: Boolean,
    val description: String = "",
    /** null なら今すぐ。 */
    val scheduledStartMs: Long? = null,
) {
    init {
        require(title.isNotBlank() && title.length <= 100) { "題は1〜100字" }
    }
}

enum class IngestStatus { READY, ACTIVE, INACTIVE }

enum class IngestHealth { GOOD, OK, BAD, NO_DATA }

/** 映像の入口。[streamKey] は秘密。 */
data class IngestStream(
    val id: String,
    /** 例 `rtmps://a.rtmps.youtube.com:443/live2`。 */
    val rtmpsUrl: String,
    val backupRtmpsUrl: String? = null,
    val streamKey: Secret,
    val status: IngestStatus,
    val health: IngestHealth = IngestHealth.NO_DATA,
    /** 健康度の指摘（YouTube の `configurationIssues[].type`）。 */
    val issues: List<String> = emptyList(),
)

enum class LiveApiError {
    /** 回線断・時間切れ・5xx。読むだけの要求は開き直してよい。書く要求は、先に状態を読んで二重にならないか確かめる。 */
    TRANSIENT,
    UNAUTHORIZED,

    /** チャンネルでライブ配信が有効になっていない。 */
    LIVE_NOT_ENABLED,
    FORBIDDEN,
    NOT_FOUND,
    INVALID_REQUEST,

    /** 今の状態からは移せない（映像がまだ届いていない、既に終わっている など）。 */
    INVALID_TRANSITION,
    RATE_LIMITED,
    QUOTA_EXCEEDED,
}

/** [reason] は YouTube が返した理由の名前（例 `invalidTransition`）。認可や鍵を入れない。 */
class LiveApiException(
    val error: LiveApiError,
    val reason: String? = null,
    message: String? = null,
    cause: Throwable? = null,
) : Exception(message ?: listOfNotNull(error.name, reason).joinToString(": "), cause)

/**
 * 配信枠・映像の入口・チャットの操作（F-02・F-03・F-10）。コメントを読む口はここに置かない（[app.livecaster.core.chat.ChatHub] だけが読む）。
 *
 * 実装が守ること:
 * - 要求のたびに [QuotaLedger.record] を呼ぶ
 * - 401 は認可を取り直して1回だけやり直す
 * - 失敗は [LiveApiException] だけで投げる。認可・配信キーを例外の文にもログにも入れない
 * - 接続先は組み立てるときに渡す（試験では擬似 YouTube につなぐ）
 */
interface LiveApi {
    suspend fun myChannel(): MyChannel

    /** 進行中の配信枠。続きから配信（F-03）の候補。 */
    suspend fun activeBroadcasts(): List<Broadcast>

    suspend fun upcomingBroadcasts(): List<Broadcast>

    suspend fun broadcast(id: String): Broadcast

    /** 枠を作る。自動開始は入り（映像が届いたら始まる）、自動終了は切り（途切れても終わらない）で作る。 */
    suspend fun createBroadcast(request: NewBroadcast): Broadcast

    /** 題・公開範囲を変える。配信中でもよい。null の欄は変えない（YouTube は書かなかった欄を消すので、実装が今の値を読んで埋める）。 */
    suspend fun updateBroadcast(id: String, title: String? = null, privacy: Privacy? = null): Broadcast

    /** 自動終了を切る（F-03）。Studio などで作った枠を続ける前に呼ぶ。もう切れていれば何もせず今の枠を返す。配信中でもよい。 */
    suspend fun disableAutoStop(id: String): Broadcast

    /** このアプリ用の入口を返す。無ければ作り、次からは同じものを使い回す（別の端末でも同じ鍵で続けられるように）。 */
    suspend fun reusableStream(): IngestStream

    suspend fun stream(id: String): IngestStream

    suspend fun bind(broadcastId: String, streamId: String): Broadcast

    /** 配信を始める。入口が [IngestStatus.ACTIVE] になってから呼ぶ。既に LIVE なら何もせず今の枠を返す。 */
    suspend fun goLive(broadcastId: String): Broadcast

    /** 配信を終える。既に COMPLETE なら何もせず今の枠を返す。**利用者が「終了」を選んだときだけ**呼ぶ。 */
    suspend fun complete(broadcastId: String): Broadcast

    /** 同時視聴者数。非公開の設定などで分からなければ null。 */
    suspend fun concurrentViewers(broadcastId: String): Long?

    suspend fun sendChat(liveChatId: String, text: String)

    suspend fun deleteChat(messageId: String)

    /** 追放。[durationSec] が null なら恒久、あれば一時停止（最長 86,400 秒）。返り値は [unban] に渡す ID。 */
    suspend fun ban(liveChatId: String, channelId: String, durationSec: Long? = null): String

    suspend fun unban(banId: String)
}
