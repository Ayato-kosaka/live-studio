package app.livecaster.core.youtube

/**
 * 使う YouTube Data API の口と、1回の単位。
 * 出所: https://developers.google.com/youtube/v3/determine_quota_cost （2026-12-30 確認）
 */
enum class ApiMethod(val units: Int) {
    CHANNELS_LIST(1),
    VIDEOS_LIST(1),
    BROADCASTS_LIST(1),
    BROADCASTS_INSERT(1),
    BROADCASTS_UPDATE(1),
    BROADCASTS_BIND(1),
    BROADCASTS_TRANSITION(1),
    BROADCASTS_DELETE(1),
    BROADCASTS_INSERT_CUEPOINT(1),
    STREAMS_LIST(1),
    STREAMS_INSERT(1),
    CHAT_STREAM_LIST(5),
    CHAT_LIST(5),
    CHAT_INSERT(20),
    CHAT_DELETE(20),
    CHAT_BAN_INSERT(200),
    CHAT_BAN_DELETE(200),
    CHAT_MODERATORS_LIST(50),
    CHAT_MODERATORS_INSERT(200),
    CHAT_MODERATORS_DELETE(200),
    VIDEO_CATEGORIES_LIST(1),
    THUMBNAILS_SET(50),
}

/**
 * 1日の割り当ての帳簿。コメントの取得と、配信枠の操作の**両方**がここに記録する。
 *
 * - 上限は既定 10,000 単位で、遠隔の設定で1台ごとの上限を配れる。日付は太平洋時間の午前0時で変わる（夏時間を考えに入れる）
 * - 失敗した要求も1回として数える（YouTube がそう数えるため）
 * - アプリを開き直しても続きから数えられるように、日付と使った量を端末に残す
 * - 割り当ては本来アプリの全利用者で分け合うので、ここで分かるのは**この端末が使った分だけ**。
 *   サーバーが「使い切った」と返したら [markExhausted] で残りを 0 にする
 */
interface QuotaLedger {
    val dailyLimit: Int

    /** 要求を送る直前に呼ぶ。 */
    fun record(method: ApiMethod)

    fun remaining(): Int

    /** 次に残りが戻る時刻（壁時計のミリ秒）。 */
    fun resetsAtEpochMs(): Long

    fun markExhausted()
}
