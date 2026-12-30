package app.livecaster.media.input

import android.graphics.SurfaceTexture
import app.livecaster.core.scene.CameraFacing
import app.livecaster.media.CameraControls
import app.livecaster.media.EngineCapabilities
import app.livecaster.media.EngineFailure
import app.livecaster.media.MicDevice
import app.livecaster.media.camera.PairStore
import app.livecaster.media.gl.SourceShape
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flowOf

/**
 * 映像と音の入口。端末のカメラとマイク（[DeviceInputs]）を、録画したファイルや生成した絵（[SyntheticInputs]）に差し替えられる。
 * 差し替えても、合成から先（GPU・符号化・送信・録画）は本物と同じものが動く。
 */
interface MediaInputs {
    val capabilities: EngineCapabilities

    /** つながっているマイク。見る人がいるあいだだけ、抜き差しを知らせる。 */
    val microphones: Flow<List<MicDevice>> get() = flowOf(emptyList())

    /** 許可が足りなければ false。 */
    fun hasPermission(): Boolean

    /** 前後のカメラを同時に使えるかを確かめた結果の置き場。 */
    val pairs: PairStore

    /** 端末の向きに合わせて絵を回すか。 */
    val followsDeviceRotation: Boolean

    /** 止まったとみなすまでの長さ。出荷する値はここの既定だけで、KVM の無いエミュレーターで試験するときだけ延ばす。 */
    val stallLimits: StallLimits get() = StallLimits()

    fun createVideo(facing: CameraFacing): FrameSource

    fun createMic(): MicSource
}

data class StallLimits(
    /** 暗い所での長い露出や、開き直しの途中と取り違えない長さ。 */
    val cameraMs: Long = 5_000,
    /** 符号化器の作り直し（続けて失敗しても3秒ほど）と取り違えない長さ。 */
    val encoderMs: Long = 8_000,
)

/** 映像の元へ頼む形。どれも途中で変わる。 */
data class FrameRequest(
    /** 配信の短辺（画素）。これより細かい絵は要らない。 */
    val shortSide: Int,
    val fps: Int,
    val controls: CameraControls,
    /** もう1台のカメラとそろって開いてから映し始める。 */
    val concurrent: Boolean = false,
    /** [CameraControls.focus] が、この元の絵（届いたまま）のどこか。左上が (0, 0)、右下が (1, 1)。 */
    val focusAt: Pair<Float, Float>? = null,
)

/**
 * 映像の元1つ。[SurfaceTexture] に絵を流し込み続ける。
 *
 * [open]・[update]・[close] は待たずに返る。[close] のあとに別の元を [open] したとき、
 * 前の元がカメラを放し終えてから新しい元が開くように、実装の側で順番を守る。
 */
interface FrameSource {
    interface Listener {
        /** 絵の形が決まった・変わった。絵が届く前に呼ぶ。 */
        fun onShape(shape: SourceShape)

        /** 絵が来なくなった理由。戻ったら null。自分で開き直し続ける。 */
        fun onProblem(failure: EngineFailure?)
    }

    /** 絵に付く時刻が、端末の起動からの経過（消灯中も進む方）か。false なら `System.nanoTime` と同じ時計。 */
    val usesBootTime: Boolean

    fun open(output: SurfaceTexture, request: FrameRequest, listener: Listener)

    fun update(request: FrameRequest)

    /** 開いているのに絵が来ないときに、開き直す。自分で開き直している途中なら何もしない。 */
    fun restart() = Unit

    /** 1度だけ呼ぶ。もう [SurfaceTexture] に触らなくなったら [onClosed] を呼ぶ（そのあとで片づけられるように）。 */
    fun close(onClosed: () -> Unit)
}

/**
 * 外から届く映像と音（場面の [app.livecaster.core.scene.Layer.Feed]）。外部カメラの受信（F-17）と画面の取り込み（F-20）が作り、
 * [app.livecaster.media.LiveEngine.setFeed] に渡す。渡した側が片づける。エンジンは [createVideo] で開いたものだけを閉じる。
 */
interface FeedInput {
    /**
     * 場面に出すたびに呼ぶ。出していないあいだは開かないので、復号も取り込みもここから始める。
     * 届く絵は、はじめから立っていること（[SourceShape.followsDevice] は false）。
     * 描くスレッドから呼ぶので、待たない・例外を投げない。届かない・切れたことは [FrameSource.Listener.onProblem] で知らせ
     * （理由は問わない）、戻ったら null を知らせる。そのあいだ、絵は描かれない。
     */
    fun createVideo(): FrameSource

    /** null なら音は無い。場面に出していなくても混ぜる（消すには音量を 0 にする）。 */
    val audio: FeedAudio?
}

/** 外から届く音。48kHz・ステレオ・-1〜1。 */
fun interface FeedAudio {
    /**
     * 届いている分を [out] に左右交互で入れる。足りなければ残りを 0 で埋める。
     * 音のスレッドから呼ぶので、待たない・例外を投げない。
     */
    fun read(out: FloatArray)
}

/** 音の元。48kHz・モノラル・16ビット。1つのスレッドから順に呼ぶ。 */
interface MicSource : AutoCloseable {
    /** @throws java.io.IOException 開けない（使われている・壊れている）。 */
    fun open()

    /** [buffer] がいっぱいになるまで待つ。false なら読めなくなった（呼ぶ側が閉じて開き直す）。 */
    fun read(buffer: ShortArray): Boolean

    /** 使うマイク（[MicDevice.key]）。null か、つながっていなければ端末のマイク。次の [open] から効く。 */
    fun select(key: String?) = Unit

    /** 直前の [read] の先頭の音を拾った時刻。端末の起動からの経過（ナノ秒）。 */
    fun lastBlockStartNs(): Long

    override fun close()
}
