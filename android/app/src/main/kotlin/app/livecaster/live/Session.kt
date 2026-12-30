package app.livecaster.live

import app.livecaster.core.Clock
import app.livecaster.core.control.QualityController
import app.livecaster.core.metrics.MarkKind
import app.livecaster.core.metrics.SessionLog
import app.livecaster.core.metrics.SessionMark
import app.livecaster.core.youtube.LiveApi
import app.livecaster.device.ProcessLoad
import app.livecaster.stream.PublishTarget
import app.livecaster.stream.StreamPublisher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.job
import java.io.File

/** 配信1回ぶんの持ち物。[LiveController] の中だけで使う。 */
internal class Session(
    val target: PublishTarget,
    /** 配信キーだけの配信では null。 */
    val api: LiveApi?,
    val publisher: StreamPublisher,
    val quality: QualityController,
    val log: SessionLog,
    val tracker: OutcomeTracker,
    val startedAtMs: Long,
    val title: String,
    private val clock: Clock,
    parent: CoroutineScope,
) {
    val id: String get() = log.header.sessionId

    /** この配信のあいだだけ動く仕事。 */
    val jobs = CoroutineScope(parent.coroutineContext + SupervisorJob(parent.coroutineContext[Job]))

    val recordings = mutableListOf<File>()
    var recordingInterrupted = false

    /** YouTube の側で配信が始まったのを見た。 */
    var reachedLive = false
    var load: ProcessLoad? = null
    var headroom: Float? = null

    fun mark(kind: MarkKind, detail: String = "") = log.mark(SessionMark(clock.monotonicMs() - startedAtMs, kind, detail))

    suspend fun stopJobs() = jobs.coroutineContext.job.cancelAndJoin()
}
