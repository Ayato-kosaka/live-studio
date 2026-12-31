package app.livecaster.core.chat

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.StateFlow

/** 既定値は仕様6章。 */
data class ChatHubConfig(
    /** 画面用に持つ普通のコメントの上限。超えたら古いものから捨てる。 */
    val retainedEvents: Int = 2_000,
    /** 画面用に持つ投げ銭・加入の上限。普通のコメントとは別に数え、超えたら古いものから捨てる。件数と合計は変わらない。 */
    val retainedSupport: Int = 2_000,
    /** 重複を見分けるために覚えておく [ChatEvent.dedupeKey] の数。先頭から開き直したときに再び届く量より十分大きくする。 */
    val dedupeWindow: Int = 50_000,
    /** 画面への通知の最短の間隔。毎秒4回。 */
    val displayIntervalMs: Long = 250,
    /** 1回の通知で画面に足す普通のコメントの上限。人が読める量に間引く。 */
    val displayTextPerUpdate: Int = 10,
    /** 受け手1つあたりの、渡し待ちの上限。 */
    val subscriberCapacity: Int = 10_000,
) {
    init {
        require(retainedEvents > 0 && retainedSupport > 0)
        require(dedupeWindow >= maxOf(retainedEvents, retainedSupport))
        require(displayIntervalMs >= 250) { "画面への通知は毎秒4回まで（仕様6章）" }
        require(displayTextPerUpdate > 0)
        require(subscriberCapacity > 0)
    }
}

enum class ChatConnection {
    STOPPED,
    CONNECTING,
    LIVE,

    /** 失敗して、間を空けて開き直す途中。画面には最後の表示を残す。 */
    RETRYING,

    /** 1日の割り当てを使い切って止めた。 */
    QUOTA_EXHAUSTED,

    /** 認可・権限の問題で止めた。利用者の操作が要る。 */
    AUTH_REQUIRED,

    /** 配信のチャットが終わった。 */
    ENDED,
}

/** コメント取得の状態と数。数は間引く前の正確な値で、[ChatHub.start] からの累計。 */
data class ChatHubState(
    val connection: ChatConnection = ChatConnection.STOPPED,
    val sourceKind: ChatSource.Kind? = null,
    /** 重複を除いた後の件数。 */
    val received: Long = 0,
    val receivedSupport: Long = 0,
    val duplicates: Long = 0,
    /** 今日の割り当ての残り（単位）。 */
    val quotaRemaining: Int? = null,
    /** 割り当てを保たせるために、開き直しの前に空けている間隔。この間に届いた分は、次に開いたときにまとめて届く（遅れるだけで、失わない）。 */
    val currentIntervalMs: Long = 0,
)

/** 画面に出す分。[StateFlow] に載せるので、中身は変えずに作り直す。 */
data class ChatDisplay(
    /** 画面に足してよいコメント。古い順。消された・追放された人の分は含まない。 */
    val events: List<ChatEvent> = emptyList(),
    /** 間引いて画面に出さなかった普通のコメントの累計。 */
    val skippedTexts: Long = 0,
)

/** 同じ配信の前の回までに受け取った投げ銭・加入。アプリが落ちたあとの続きで、一覧に戻し、二度知らせないために渡す。 */
class EarlierSupport(
    /** 古い順。消された分も入れる（もう一度届いたときに、受け手に渡さないため）。 */
    val events: List<ChatEvent.Support> = emptyList(),
    /** [events] のうち、消された分の ID。一覧に戻さない。 */
    val removedIds: Set<String> = emptySet(),
)

/** 受け手に渡す束。 */
data class ChatBatch(
    /** 届いた順。重複は除いてある。 */
    val events: List<ChatEvent>,
    /** 受け手が遅く、渡し待ちの上限を超えたために捨てた普通のコメントの数（この束の直前まで）。ふだんは 0。 */
    val missedTexts: Long = 0,
)

/**
 * コメントの窓口。**アプリの中で YouTube のコメントを取りに行くのは、これ1つだけ**（F-09）。
 * 画面・映像への固定・投げ銭の通知・記録は、全部ここから受け取る。
 *
 * 実装が守ること（仕様6章）:
 * - 重複は [ChatEvent.dedupeKey] で除く。受け手には同じものを二度渡さない
 * - 取得は streamList、使えないとき（[ChatSourceError.UNSUPPORTED]・くり返す失敗）は list に切り替える
 * - 要求の前に [app.livecaster.core.youtube.QuotaLedger] に記録し、残りに応じて間隔を延ばす。残りが無ければ止める
 * - 受け手の1つが遅くても、ほかの受け手と取得を止めない
 * - [ChatEvent.Support] は間引かず、受け手（[batches]）には全件を渡す。画面用の一覧だけは、新しい順に [ChatHubConfig.retainedSupport] 件まで
 * - 端末の中だけで動き、コメントの本文と投稿者をログに書かない
 *
 * どの関数も、どのスレッドから呼んでもよい。
 */
interface ChatHub {
    val state: StateFlow<ChatHubState>

    /** 画面用。間引き済みで、更新は毎秒4回まで。 */
    val display: StateFlow<ChatDisplay>

    /** 映像に固定しているコメント。消された・投稿者が追放されたら自動で null になる。 */
    val pinned: StateFlow<ChatEvent?>

    /**
     * 全件の受け口。記録・投げ銭の通知に使う。collect するたびに独立した渡し待ちを持ち、collect を始めた後に届いた分から渡す。
     * 渡し待ちが上限を超えたら普通のコメントだけを捨て、数を [ChatBatch.missedTexts] で知らせる。
     * [subscriber] は計測の記録に出す名前（例 "alert"・"recorder"）。
     */
    fun batches(subscriber: String): Flow<ChatBatch>

    /**
     * 取得を始める。既に同じ [liveChatId] で動いていれば何もしない。別の ID なら、前のものを止めて数を 0 から始める。
     * [earlier] は、別の ID で始めるときだけ使う。一覧には出すが、受け手には渡さず、数にも入れない。
     */
    fun start(liveChatId: String, earlier: EarlierSupport = EarlierSupport())

    /** 取得を止める。画面の表示と固定は残す。 */
    fun stop()

    /** 保持しているコメントを固定する。見つからなければ false。 */
    fun pin(eventId: String): Boolean

    fun unpin()

    /** 非表示にした直後に、YouTube からの知らせを待たずに手元から消す。 */
    fun removeLocally(eventId: String)

    /** 追放した直後に、その人のコメントを手元から消す。いままでに投稿した分は、後から届いても画面に出さない。 */
    fun removeAuthorLocally(channelId: String)

    /**
     * このアプリの中だけで隠している人。新しい順。別の配信に替えるまで、メモリにだけ持つ。
     * [batches] には隠した人の分も渡す（数と投げ銭の記録のため）。画面や映像に出す受け手は、自分で除く。
     */
    val hidden: StateFlow<List<ChatAuthor>>

    /** その人の、これまでとこれからのコメントを画面に出さない。YouTube には知らせないので、割り当ても使わない。 */
    fun hideAuthor(author: ChatAuthor)

    /** これから届く分から、また出す。 */
    fun showAuthor(channelId: String)
}
