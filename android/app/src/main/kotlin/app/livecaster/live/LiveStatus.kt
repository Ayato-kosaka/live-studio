package app.livecaster.live

import app.livecaster.core.control.QualityState
import app.livecaster.core.scene.Stroke
import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.BroadcastSetup
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.PublicLive
import app.livecaster.media.AudioControls
import app.livecaster.media.CameraControls
import app.livecaster.media.EngineFailure
import app.livecaster.media.EngineState
import app.livecaster.media.InsetState
import app.livecaster.media.RecordingState
import app.livecaster.stream.DelayProgress
import app.livecaster.stream.PublishState
import java.io.File

/** 配信の進み具合。 */
enum class Stage {
    /** 配信していない。 */
    PREPARING,

    /** 「配信を始める」から、映像が届き始めるまで。 */
    STARTING,

    /** 配信中。つなぎ直しているあいだも、利用者が終えるまでここ。 */
    LIVE,
    ENDING,
}

/** 始められなかった理由。画面はこれを利用者の次の一手に直す。 */
enum class StartFailure {
    NO_STREAM_KEY,
    PERMISSION,
    CAMERA,
    MICROPHONE,
    ENCODER,

    /** 配信キーが違う、または同じキーで別の端末が配信している。 */
    REJECTED,
    SIGN_IN,
    LIVE_NOT_ENABLED,
    QUOTA,
    NETWORK,

    /** 続きから始めようとした配信が、もう終わっている。 */
    BROADCAST_ENDED,

    /** OS が裏での開始を断った。画面を開いて始め直せば通る。 */
    BACKGROUND,
    OTHER,
}

/** 何を始めるか。 */
sealed interface StartRequest {
    /** 保存した配信キーで配信する。 */
    data object StreamKey : StartRequest

    /** 新しい配信枠を作って配信する。 */
    data class NewBroadcast(
        val title: String,
        val privacy: Privacy,
        val madeForKids: Boolean,
        val setup: BroadcastSetup = BroadcastSetup(),
        val thumbnail: File? = null,
    ) : StartRequest

    /** 進行中の配信枠に、この端末から続ける（F-03）。 */
    data class Continue(val broadcastId: String) : StartRequest
}

/** 画面と通知が見る、配信の全部。時刻は単調時計。 */
data class LiveStatus(
    val stage: Stage = Stage.PREPARING,
    val engine: EngineState = EngineState.Idle,
    val problems: Set<EngineFailure> = emptySet(),
    val publish: PublishState = PublishState.Idle,
    val quality: QualityState? = null,
    /** 熱のために落としているもののうち、使っているもの。文にするのは ui の `heatText`。 */
    val heat: Set<HeatCut> = emptySet(),
    /** 配信を始めた時刻。つなぎ直しても変わらない。 */
    val startedAtMs: Long? = null,
    val broadcast: Broadcast? = null,
    val viewers: Long? = null,
    val likes: Long? = null,
    /** 配信キーで配信しているときに、URL から読んでいる公開の配信（F-35）。 */
    val publicLive: PublicLive? = null,
    /** 枠に付けられなかった設定。配信は続いている。 */
    val setupProblems: Set<SetupPart> = emptySet(),
    val sentKbps: Int = 0,
    val camera: CameraControls = CameraControls(),
    /** もう1つのカメラの小窓を、いまどう出しているか（F-04）。 */
    val inset: InsetState = InsetState(),
    val audio: AudioControls = AudioControls(),
    /** 利用者が消音にしている。通話で切れているときは [mutedByCall]。 */
    val micMuted: Boolean = false,
    val mutedByCall: Boolean = false,
    val micPeak: Float = 0f,

    /** 選んだ曲を読めない（消された・許可が切れたなど）。 */
    val bgmFailed: Boolean = false,
    /** 選んだ画質で始められず、H.264・30コマ・1080p までに下げている（F-27）。 */
    val reducedVideo: Boolean = false,
    /** カメラを隠し、代わりの絵を出している（F-28）。 */
    val cameraOff: Boolean = false,
    /** オープニングから本編へ移る時刻。流していなければ null（F-22）。 */
    val openingEndsAtMs: Long? = null,
    /** 遅らせて送っているときの進み。遅らせていなければ null（F-30）。 */
    val delay: DelayProgress? = null,
    /** 撮るのは終えて、溜めた残りを送っている。 */
    val sendingRest: Boolean = false,
    /** 映像の上に描いた線（F-23）。 */
    val drawing: List<Stroke> = emptyList(),
    val recording: RecordingState = RecordingState.Off,
    val startFailure: StartFailure? = null,
    /** 終えた直後の配信。まとめを開いたら [LiveController.recapShown] で消す。 */
    val finishedRecapId: String? = null,
    /** 題の変更・終了などで、YouTube に届かなかった操作がある。 */
    val apiProblem: Boolean = false,
    /** コメントを読めないまま、しばらくやり直しが続いている。 */
    val chatStalled: Boolean = false,
) {
    /** いま読めるコメント欄。 */
    val chatId: String? get() = broadcast?.liveChatId ?: publicLive?.liveChatId

    val isOnAir: Boolean get() = stage == Stage.STARTING || stage == Stage.LIVE || stage == Stage.ENDING
}
