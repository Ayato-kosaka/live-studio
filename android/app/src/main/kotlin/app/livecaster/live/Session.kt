package app.livecaster.live

import app.livecaster.core.Clock
import app.livecaster.core.control.QualityController
import app.livecaster.core.metrics.InsightsRecorder
import app.livecaster.core.metrics.MarkKind
import app.livecaster.core.metrics.SessionInsights
import app.livecaster.core.metrics.SessionLog
import app.livecaster.core.metrics.SessionMark
import app.livecaster.core.profile.OutcomeRecorder
import app.livecaster.core.remote.Feature
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.youtube.LiveApi
import app.livecaster.data.SessionRecorder
import app.livecaster.device.ProcessLoad
import app.livecaster.media.EngineFailure
import app.livecaster.stream.DelayedPublisher
import app.livecaster.stream.PublishTarget
import app.livecaster.stream.StreamPublisher
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.job
import kotlinx.coroutines.sync.Mutex

/** 1秒ごとに今の値を渡すと、いちばん長く使ったものが分かる。 */
internal class LongestUse<T : Any> {
    private val seconds = HashMap<T, Int>()
    val longest: T? get() = seconds.maxByOrNull { it.value }?.key

    fun tick(value: T) {
        seconds.merge(value, 1, Int::plus)
    }
}

/** 配信1回ぶんの持ち物。[LiveController] の中だけで使う。 */
internal class Session(
    val target: PublishTarget,
    /** 配信キーだけの配信では null。 */
    val api: LiveApi?,
    val publisher: StreamPublisher,
    val quality: QualityController,
    val log: SessionLog,
    val outcome: OutcomeRecorder,
    val startedAtMs: Long,
    val title: String,
    private val clock: Clock,
    parent: CoroutineScope,
) {
    val id: String get() = log.header.sessionId

    /** この配信のあいだだけ動く仕事。 */
    val jobs = CoroutineScope(parent.coroutineContext + SupervisorJob(parent.coroutineContext[Job]))

    /** 遅らせて送っているときだけ。[publisher] と同じもの。 */
    val delayed = publisher as? DelayedPublisher

    /** 映像の見張り。撮り終えたら、作り直さないように先に止める。 */
    var engineWatch: Job? = null

    /** 送信の始め直しを1つずつ行う（送信の失敗と、映像の作り直しが重なることがある）。 */
    val sending = Mutex()

    /** 終えたあとに見せる移り変わり。 */
    val insights = InsightsRecorder(log.header.startedAtEpochMs)

    /** 端末の中のデータベースに書く係。YouTube か配信キーの先につながってから作る。 */
    var record: SessionRecorder? = null

    /** 続きから配信しても、枠の最初から数える投げ銭。 */
    var support = InsightsRecorder(0)

    /** この回でコメントを読み始めた枠。前の回から残っていた通知は、初めて読むときにだけ渡す。 */
    val readIds = mutableSetOf<String>()

    /** 配信の途中でログアウトした。YouTube から受け取ったものを、もう残さない。 */
    var signedOut = false

    /** つないだ直後には、始める前の投げ銭も届く。これより前のものは、一覧に入れるだけで鳴らさない。 */
    val alertsSinceMs = log.header.startedAtEpochMs - SessionInsights.SLACK_MS

    val recordings = mutableListOf<File>()
    var recordingInterrupted = false

    /** 利用者は録画し続けたい。映像を作り直したあと、続きを録るために覚える。 */
    var wantsRecording = false

    /** YouTube の側で配信が始まったのを見た。 */
    var reachedLive = false
    var load: ProcessLoad? = null
    var headroom: Float? = null

    fun mark(kind: MarkKind, detail: String = "") {
        val mark = SessionMark(clock.monotonicMs() - startedAtMs, kind, detail)
        log.mark(mark)
        record?.mark(mark)
    }

    private var features = emptySet<Feature>()
    private var problems = emptySet<EngineFailure>()

    /** 前に呼んでからの違いだけを記録する。毎秒呼ぶので、1秒より短い入切は残らない。 */
    fun markChanges(inUse: Set<Feature>, active: Set<EngineFailure>) {
        (inUse - features).forEach { mark(MarkKind.FEATURE_ON, it.name) }
        (features - inUse).forEach { mark(MarkKind.FEATURE_OFF, it.name) }
        (active - problems).forEach { mark(MarkKind.ERROR, it.name) }
        features = inUse
        problems = active
    }

    /** いちばん長く使ったものが、次の初期値の材料になる（仕様5章）。 */
    val sceneUse = LongestUse<String>()
    val effectUse = LongestUse<EffectSettings>()

    suspend fun stopJobs() = jobs.coroutineContext.job.cancelAndJoin()
}
