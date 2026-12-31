package app.livecaster.media

import android.net.Uri
import android.view.Surface
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.Resolution
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.encoded.VideoCodec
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
    /** 途中では変えない。始められなければ、H.264・30コマ・1080p に下げて始める（[EngineStats.reducedVideo]）。 */
    val codec: VideoCodec = VideoCodec.H264,
    /** 動く画像を動かしてよいか。false なら最初の1枚だけを出す（F-25）。文字の動きは場面の側で決める。 */
    val animatedImages: Boolean = true,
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

    /** 顔を探すモデルを動かせない。顔の補正だけが掛からず、配信は続いている。 */
    FACE,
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
        /** 書き終えたときの、ファイルの名前。まだ1本も書き始めていなければ null。 */
        val fileName: String? = null,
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
    val maxFps: Int = 30,
    /** 画面の1点に合わせて、ピントを固定できる。 */
    val hasFocusPoint: Boolean = false,
    /** null なら ISO とシャッターを選べない。 */
    val manualExposure: ManualExposureRange? = null,
    /** 選べるホワイトバランス。自動しか無ければ空。 */
    val whiteBalances: Set<WhiteBalance> = emptySet(),
    /** 1倍より広い絵が、別のカメラのもの。1倍をまたぐと開き直しになるので、指の広げ狭めではまたがせない。 */
    val wideIsSeparate: Boolean = false,
)

/** 反対側のカメラの小窓を、いまどう出しているか。 */
enum class InsetMode {
    /** 小窓を置いていない。 */
    OFF,

    /** この端末で両方を続けて使えるかを、実際に開いて確かめている。準備の画面だけ。絵はもう出ている。 */
    CHECKING,

    /** 動く映像。 */
    MOVING,

    /** 1枚撮っている。主の映像は最後のコマで止まっている。 */
    SHOOTING,

    /** 写真。 */
    PHOTO,
}

/** 小窓が動く映像ではなく写真になっている理由。 */
enum class PhotoReason {
    /** この端末では、前後を同時に使えない。 */
    DEVICE,

    /** 配信中に初めて置いたので、同時に使えるかをまだ確かめていない。配信が終わったら確かめる。 */
    UNPROVEN,

    /** 1倍より広い絵を使っている。1倍に戻すと、動く映像に戻る。 */
    WIDE,

    /** 端末が熱い。 */
    HEAT,

    /** 冷めた。戻すと主の映像が一度止まるので、[LiveEngine.refreshInset] を待っている。 */
    COOLED,

    /** 途中で途切れた。 */
    TROUBLE,
}

data class InsetState(
    val mode: InsetMode = InsetMode.OFF,
    /** 写真のとき（撮っている途中も）だけ。 */
    val reason: PhotoReason? = null,
    /** 写真を撮った時刻（単調時計）。まだ1枚も無ければ null。 */
    val photoAtMs: Long? = null,
    /** 撮り直すあいだ、主の映像が止まる時間。この端末で測ったことが無ければ null。 */
    val shotMs: Int? = null,
    /** 動く映像のとき、主と小窓のカメラに頼んでいるコマ数。 */
    val mainFps: Int? = null,
    val pipFps: Int? = null,
)

data class ManualExposureRange(val iso: IntRange, val shutterNs: LongRange)

/** 符号化の1つの組み合わせ。 */
data class VideoMode(val codec: VideoCodec, val resolution: Resolution, val fps: Int)

/** 端末でできること。画面は、できない操作を出さない。 */
data class EngineCapabilities(
    val cameras: List<CameraCapabilities>,
    /**
     * OS が「前後同時に使える」と宣言しているか。**小窓を出せるかの判断には使わない。** 宣言が無くても同時に使える端末があり、
     * 使えない端末でも写真の小窓は出せる。出せるかは [hasFrontAndBack]、いまの出し方は [LiveEngine.inset] を見る。
     */
    val frontAndBackTogether: Boolean,
    val videoModes: Set<VideoMode> = BASIC_VIDEO_MODES,
) {
    /** 前後のカメラが両方あり、小窓（[app.livecaster.core.scene.Layer.CameraPip]）を出せる。 */
    val hasFrontAndBack: Boolean get() = cameras.map { it.facing }.toSet().size > 1

    companion object {
        /** どの端末でも試す組み合わせ。 */
        val BASIC_VIDEO_MODES: Set<VideoMode> = Resolution.entries.filter { it <= Resolution.P1080 }
            .map { VideoMode(VideoCodec.H264, it, 30) }.toSet()
    }
}

/** ホワイトバランス。色温度の数ではなく、周りの光で選ぶ（機種ごとの色の調整が、そのまま効くため）。 */
enum class WhiteBalance { INCANDESCENT, FLUORESCENT, DAYLIGHT, CLOUDY, SHADE }

/** 配信の画の中の1点。左上が (0, 0)、右下が (1, 1)。 */
data class FocusPoint(val x: Float, val y: Float) {
    init {
        require(x in 0f..1f && y in 0f..1f)
    }
}

/** カメラの操作（F-04・F-28）。範囲の外は [CameraCapabilities] に収める。どのカメラを映すかは場面の [app.livecaster.core.scene.Layer.Camera] が決める。 */
data class CameraControls(
    val zoom: Float = 1f,
    val exposureEv: Float = 0f,
    val stabilization: Boolean = true,
    val torch: Boolean = false,
    /** ここに合わせて固定する。null なら自動で合わせ続ける。変えるたびに合わせ直す。 */
    val focus: FocusPoint? = null,
    /** 片方だけ決めたら、もう片方は、決めたときに自動で選ばれていた値に固定する。両方 null なら自動。 */
    val iso: Int? = null,
    val shutterNs: Long? = null,
    /** null なら自動。 */
    val whiteBalance: WhiteBalance? = null,
) {
    /** 手で決めたものがあるか。 */
    val isManual: Boolean get() = focus != null || exposureEv != 0f || iso != null || shutterNs != null || whiteBalance != null

    /** ピント・明るさ・ISO・シャッター・色を自動に戻す。 */
    fun automatic(): CameraControls =
        copy(focus = null, exposureEv = 0f, iso = null, shutterNs = null, whiteBalance = null)
}

/** BGM（F-08・F-29）。端末内の曲だけ。[tracks] の順に流す。読めない曲は飛ばす。 */
data class BgmSettings(
    val tracks: List<Uri>,
    val volume: Float = 0.3f,
    /** 最後まで流したら、最初の曲に戻る。 */
    val loop: Boolean = true,
    /** 声が入っているあいだ下げる。 */
    val duckWhileSpeaking: Boolean = true,
) {
    init {
        require(volume in 0f..1f)
        require(tracks.isNotEmpty())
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
    /** 通知の音。貼り付けごとの音量に掛ける。 */
    val alertVolume: Float = 1f,
    /** 動画と曲の貼り付け（F-22）。貼り付けごとの音量に掛ける。 */
    val playlistVolume: Float = 1f,
    /** 使うマイク（[MicDevice.key]）。null か、つながっていなければ端末のマイク。 */
    val microphone: String? = null,
    val noiseReduction: Boolean = false,
) {
    init {
        require(micGain in 0f..4f)
        require(feedVolume.values.all { it in 0f..2f })
        require(alertVolume in 0f..2f && playlistVolume in 0f..2f)
    }
}

/** 選べるマイク1つ。[key] は、抜いて差し直しても同じ。 */
data class MicDevice(val key: String, val kind: Kind, val name: String) {
    enum class Kind { BUILT_IN, WIRED, USB, BLUETOOTH }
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
    /** 頼まれた画質で始められず、H.264・30コマ・1080p までに下げて配信している（F-27）。 */
    val reducedVideo: Boolean = false,
    /** BGM の曲を1つも読めない（消された・許可が切れた・対応していない形）。配信は続くので、画面で選び直しを促す。 */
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

    /** いまつながっているマイク。抜き差しで変わる。1つしか無ければ選ばせない。 */
    val microphones: StateFlow<List<MicDevice>>

    /** 小窓の出し方。場面に小窓があるあいだだけ変わる。 */
    val inset: StateFlow<InsetState>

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

    /**
     * 小窓の写真を撮り直す。[PhotoReason.COOLED] なら、動く映像に戻す。
     * 撮るあいだ、主の映像は最後のコマで止まる（[InsetState.shotMs]）。写真でないとき・熱すぎるときは何もしない。
     */
    fun refreshInset()

    /** 前後を同時に使えるかの、残してある結果を捨てて確かめ直す。準備の画面だけ。配信中は何もしない。 */
    fun recheckInset()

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
