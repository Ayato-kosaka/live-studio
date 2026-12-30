package app.livecaster.live

import app.livecaster.core.Clock
import app.livecaster.core.chat.ChatHub
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.QualityController
import app.livecaster.core.metrics.SessionHeader
import app.livecaster.core.metrics.SessionLog
import app.livecaster.core.profile.Personalizer
import app.livecaster.core.profile.ProfileStore
import app.livecaster.core.scene.SceneStore
import app.livecaster.core.youtube.LiveApi
import app.livecaster.media.LiveEngine
import app.livecaster.stream.StreamPublisher

/**
 * 配信に要る部品の束。画面と [LiveController] は、ここにある interface だけを見る。
 *
 * 中身の選び方は `createLiveParts`（ビルドの種類ごと）に1か所だけ書く。
 */
interface LiveParts {
    val clock: Clock
    val engine: LiveEngine
    val personalizer: Personalizer
    val profileStore: ProfileStore
    val sceneStore: SceneStore
    val sessionLogs: SessionLogs

    /** ログインの設定が無い版では null。そのとき画面にログインを出さず、配信キーだけで配信する（F-02）。 */
    val liveApi: LiveApi?

    /** コメントの取得には認可が要るので、[liveApi] が無ければ null。 */
    val chat: ChatHub?

    /** 配信1回ごとに作る。 */
    fun newPublisher(): StreamPublisher

    /** 配信1回ごとに作る。 */
    fun newQualityController(config: QualityConfig): QualityController
}

/** 配信ごとの記録（F-14）の置き場。 */
interface SessionLogs {
    fun create(header: SessionHeader): SessionLog

    /** 前の記録を読むために開く。消えていれば null。 */
    suspend fun open(sessionId: String): SessionLog?

    suspend fun delete(sessionId: String)
}
