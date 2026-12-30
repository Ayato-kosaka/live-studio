package app.livecaster.media

import android.net.Uri
import android.view.Surface
import app.livecaster.core.control.QualityState
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.scene.FeedSource
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.OverlayContent
import app.livecaster.core.scene.Scene
import app.livecaster.media.input.FeedInput
import kotlinx.coroutines.flow.StateFlow
import java.io.File

/** 準備するときに決める設定。変えるには [LiveEngine.release] してから準備し直す。 */
data class EngineConfig(
    val orientation: Orientation,
    /** 最初の画質。以後は [LiveEngine.applyQuality] で変える。 */
    val quality: QualityState,
    val keyFrameIntervalSec: Int = 2,
    val audioBitrateKbps: Int = 128,
) {
    init {
        require(keyFrameIntervalSec in 1..4) { "YouTube はキーフレーム4秒以内を求める" }
        require(audioBitrateKbps in 32..320)
    }
}

enum class EngineFailure {
    /** カメラ・マイクの許可が無い。 */
    PERMISSION,

    /** 他のアプリが使っている・OS に取り上げられた。戻れば自動で開き直す。 */
    CAMERA_BUSY,
    CAMERA,
    MICROPHONE,
    ENCODER,
    GPU,

    /** 外からの映像（[LiveEngine.setFeed]）が届いていない。カメラの配信は続いている。 */
    FEED,
}

sealed interface EngineState {
    data object Idle : EngineState

    data object Preparing : EngineState

    /** カメラが動き、プレビューが出せる。符号化はしていない。 */
    data object Ready : EngineState

    /** 符号化して受け手に渡している。[startedAtMs] はフレームの時刻 0 に当たる単調時計の値。 */
    data class Running(val startedAtMs: Long) : EngineState

    /** 続けられない失敗。[LiveEngine.release] してから準備し直す。 */
    data class Failed(val cause: EngineFailure) : EngineState
}

/** 止めずに続けている不具合。直ったら消える。 */
data class EngineProblems(val active: Set<EngineFailure> = emptySet())

/** 録画の状態。配信の状態とは別に持つ（録画の失敗で配信を止めないため）。 */
sealed interface RecordingState {
    data object Off : RecordingState

    data class On(
        val startedAtMs: Long,
        val bytes: Long,
        /** 分割した何本目を書いているか。1から。 */
        val part: Int,
        /** 今のビットレートで、空き容量があと何秒もつか。 */
        val remainingSec: Long,
    ) : RecordingState

    /** 終わった・失敗した。どちらも、そこまでに書けた [files] は再生できる。 */
    data class Finished(val files: List<File>, val failure: RecordingFailure? = null) : RecordingState
}

enum class RecordingFailure { NO_SPACE, WRITE_ERROR }

data class RecordingConfig(
    val directory: File,
    /** 途中で落ちたときに失う量と、1本の大きさを抑えるために分ける。 */
    val splitEveryMs: Long = 15 * 60_000,
    /** これを割ったら録画だけを止める。 */
    val minFreeBytes: Long = 1_000_000_000,
)

/** 1台のカメラでできること。 */
data class CameraCapabilities(
    val facing: CameraFacing,
    val minZoom: Float,
    val maxZoom: Float,
    /** 露出補正の範囲（EV）。 */
    val minExposureEv: Float,
    val maxExposureEv: Float,
    val hasTorch: Boolean,
    val hasStabilization: Boolean,
)

/** 端末でできること。画面は、できない操作を出さない。 */
data class EngineCapabilities(
    val cameras: List<CameraCapabilities>,
    /** `CameraManager.getConcurrentCameraIds` に前後の組があるか。false なら前後の切替に案内する（F-04）。 */
    val frontAndBackTogether: Boolean,
)

/** カメラの操作（F-04）。範囲の外は [CameraCapabilities] に収める。どのカメラを映すかは場面の [app.livecaster.core.scene.Layer.Camera] が決める。 */
data class CameraControls(
    val zoom: Float = 1f,
    val exposureEv: Float = 0f,
    val stabilization: Boolean = true,
    val torch: Boolean = false,
)

/** BGM（F-08）。端末内の曲だけ。 */
data class BgmSettings(
    val track: Uri,
    val volume: Float = 0.3f,
    val loop: Boolean = true,
    /** 声が入っているあいだ下げる。 */
    val duckWhileSpeaking: Boolean = true,
) {
    init {
        require(volume in 0f..1f)
    }
}

/** 配信に入れる前のマイクの音の受け手。 */
fun interface MicTap {
    /**
     * 48kHz・モノラル・16ビット。消音中は呼ばれない。[pcm] は使い回すので、残すなら写す。
     * 音のスレッドから呼ぶので、待たない・例外を投げない。
     */
    fun onMic(pcm: ShortArray)
}

data class AudioControls(
    /** マイクの消音。BGM と通知の音は止めない。音のデータは無音で送り続ける（止めると YouTube が異常とみなすため）。 */
    val micMuted: Boolean = false,
    /** 1 で元のまま。 */
    val micGain: Float = 1f,
    /** null なら流さない。 */
    val bgm: BgmSettings? = null,
    /** 外からの音の音量。書いていないものは 1（元のまま）。 */
    val feedVolume: Map<FeedSource, Float> = emptyMap(),
) {
    init {
        require(micGain in 0f..4f)
        require(feedVolume.values.all { it in 0f..2f })
    }
}

/** 1秒ごとの数。累計は [LiveEngine.start] から。 */
data class EngineStats(
    val capturedFps: Float = 0f,
    val encodedFps: Float = 0f,
    val droppedFrames: Long = 0,
    /** 1コマの合成にかかった時間の95パーセンタイル。 */
    val composeMsP95: Float? = null,
    /** 0〜1。画面の音量計に使う。 */
    val micPeak: Float = 0f,
    /** BGM の曲を読めない（消された・許可が切れた・対応していない形）。配信は続くので、画面で選び直しを促す。 */
    val bgmFailed: Boolean = false,
)

/** 素材の名前（場面の `assetId`）から中身のファイルを引く。無ければ null で、その貼り付けは描かない。 */
fun interface AssetResolver {
    fun resolve(assetId: String): File?
}

/**
 * カメラから符号化までと録画の全部（仕様2章）。前面サービスが1つ持つ。画面が消えても・回転しても作り直さない。
 *
 * ```
 * カメラ → GPU で1回だけ合成 → 符号化1本 → addSink の受け手（送信）と録画
 *                              └→ プレビュー（同じ合成済みの画）
 * ```
 *
 * 実装が守ること:
 * - 画素を CPU に戻さない。文字・画像は、変わったときだけテクスチャを作り直す
 * - 受け手を増やしても符号化は1本。録画の遅れ・失敗は [recording] に出すだけで、配信に影響させない
 * - [setScene]・[setOverlay]・[setFeed]・[setEffects]・[setCameraControls]・[setAudioControls]・[applyQuality] は [EngineState.Running] のまま効く。
 *   どれも最後に渡した値が正で、準備の前に渡した値も、準備ができたら効く
 * - カメラが取り上げられても符号化を止めない（最後の画を出し続け、[problems] に出す）。背面・消灯でも続ける
 * - `suspend` でない関数は待たない。どのスレッドから呼んでもよい
 *
 * media は stream を知らない。app が [addSink] で送信をつなぎ、送信の `keyFrameRequests` を [requestKeyFrame] に渡す。
 */
interface LiveEngine : AutoCloseable {
    val state: StateFlow<EngineState>
    val problems: StateFlow<EngineProblems>
    val stats: StateFlow<EngineStats>
    val recording: StateFlow<RecordingState>
    val capabilities: EngineCapabilities

    /** カメラとマイクを開き、[EngineState.Ready] まで進める。許可は呼ぶ前に取っておく。失敗は [EngineState.Failed] に出す（投げない）。 */
    suspend fun prepare(config: EngineConfig)

    /** カメラとマイクを放し、[EngineState.Idle] に戻す。走っていれば先に [stop] する。 */
    suspend fun release()

    /** プレビューの出し先。符号化とは別で、付け外ししても配信に影響しない。[surface] が消える前に必ず [detachPreview] を呼ぶ。 */
    fun attachPreview(surface: Surface, width: Int, height: Int)

    /**
     * 描画が [surface] を使い終わるまで待って返る（`surfaceDestroyed` の中から呼べるように）。待つのはこの関数だけ。
     * 既に別の面に替わっていれば何もしない（準備と配信中の画面が入れ替わるとき、前の面の片づけが後から来ることがある）。
     */
    fun detachPreview(surface: Surface)

    /** 受け手を足す。走っている途中なら、いまの形を渡し、次のキーフレームから渡し始める。 */
    fun addSink(sink: EncodedFrameSink)

    fun removeSink(sink: EncodedFrameSink)

    /**
     * 符号化を始める。準備のあとに失敗していたら何もせず、[EngineState.Failed] のまま返る（準備からここまでの間にも、
     * カメラや GPU は失われる）。準備していなければ [IllegalStateException]。
     */
    suspend fun start()

    /** 符号化を止め、録画を閉じて [EngineState.Ready] に戻る。走っていなければ何もしない。 */
    suspend fun stop()

    /** 向き（縦横）が [EngineConfig.orientation] と違う場面は、置き場所の割合のまま今の向きに描く。 */
    fun setScene(scene: Scene)

    fun setOverlay(content: OverlayContent)

    /**
     * 外から届く映像と音をつなぐ。null で外す。絵を出すのは、場面に同じ種類の [app.livecaster.core.scene.Layer.Feed] があるあいだだけ。
     * 届かなくなっても配信は続く（[EngineFailure.FEED] を [problems] に出す）。
     */
    fun setFeed(source: FeedSource, input: FeedInput?)

    /** マイクの音を横から受ける（F-21 の字幕）。null でやめる。受け手が遅れても・失敗しても、配信の音は変わらない。 */
    fun setMicTap(tap: MicTap?)

    fun setEffects(effects: EffectSettings)

    fun setCameraControls(controls: CameraControls)

    fun setAudioControls(controls: AudioControls)

    /** 自動制御の結果を反映する。解像度が変わるときだけ符号化器を作り直し、そのほかは止めずに変える。同じ値なら何もしない。 */
    fun applyQuality(quality: QualityState)

    /** できるだけ早くキーフレームを出す。 */
    fun requestKeyFrame()

    /** [EngineState.Running] のあいだだけ始められる。失敗は投げずに [recording] に出す。 */
    fun startRecording(config: RecordingConfig)

    suspend fun stopRecording()

    override fun close()
}
