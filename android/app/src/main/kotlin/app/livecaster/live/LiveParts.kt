package app.livecaster.live

import app.livecaster.core.Clock
import app.livecaster.core.chat.ChatHub
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.QualityController
import app.livecaster.core.metrics.SessionHeader
import app.livecaster.core.metrics.SessionLog
import app.livecaster.core.metrics.SessionSummary
import app.livecaster.core.profile.Personalizer
import app.livecaster.core.profile.ProfileStore
import app.livecaster.core.remote.RemoteDecision
import app.livecaster.core.scene.SceneStore
import app.livecaster.core.youtube.LiveApi
import app.livecaster.core.youtube.StudioApi
import app.livecaster.media.LiveEngine
import app.livecaster.stream.StreamPublisher
import java.io.OutputStream

/**
 * 配信に要る部品の束。画面と [LiveController] は、ここにある interface だけを見る。
 *
 * アプリの中身は [DefaultLiveParts] だけ。仮の部品は試験のソースにしか無い。
 */
interface LiveParts {
    val clock: Clock
    val engine: LiveEngine
    val profileStore: ProfileStore
    val sceneStore: SceneStore
    val sessionLogs: SessionLogs

    /** ログインの設定が無い版では null。そのとき画面にログインを出さず、配信キーだけで配信する（F-02）。 */
    val liveApi: LiveApi?

    /** 枠の設定・広告・管理者・数。[liveApi] があるときだけある。 */
    val studio: StudioApi? get() = null

    /** ログインなしのコメント。API キーの無い版では null で、画面に項目を出さない（F-35）。 */
    val publicChat: PublicChat? get() = null

    /** コメントの取得には認可か API キーが要るので、[liveApi] も [publicChat] も無ければ null。 */
    val chat: ChatHub?

    /** この端末が1日に使ってよい、YouTube API の割り当て。遠隔の設定で配る。 */
    fun limitQuota(units: Int) = Unit

    /** 前に呼んでから、コメントが届いてから渡すまでに遅れた最大。測れなければ null。 */
    fun takeChatLagMs(): Long?

    /** [decision] は、次の配信に使う遠隔の設定。 */
    fun personalizer(decision: RemoteDecision): Personalizer

    /** 配信1回ごとに作る。[delayMs] が 0 でなければ、その長さだけ遅らせて送る。 */
    fun newPublisher(delayMs: Long): StreamPublisher

    /** 配信1回ごとに作る。 */
    fun newQualityController(config: QualityConfig): QualityController
}

/** 配信ごとの記録（F-14）の置き場。 */
interface SessionLogs {
    /** 古い記録を片づけてから作る。 */
    suspend fun create(header: SessionHeader): SessionLog

    /** 終わった回・途中で落ちた回のまとめ。記録が無い・読めないなら null。 */
    suspend fun summary(sessionId: String): SessionSummary?

    /** 書き出せなければ [java.io.IOException]。[out] は閉じない。 */
    suspend fun export(sessionId: String, out: OutputStream)

    suspend fun delete(sessionId: String)

    /** [startedBeforeEpochMs] より前に始まった回から、YouTube から受け取った数を消す。書いている途中の回には使わない。 */
    suspend fun forgetYouTube(startedBeforeEpochMs: Long, startedAfterEpochMs: Long = Long.MAX_VALUE)

    /** 1回ぶんだけ消す。 */
    suspend fun forgetYouTube(sessionId: String)
}
