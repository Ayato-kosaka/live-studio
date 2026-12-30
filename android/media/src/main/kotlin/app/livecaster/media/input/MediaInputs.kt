package app.livecaster.media.input

import android.graphics.SurfaceTexture
import app.livecaster.core.scene.CameraFacing
import app.livecaster.media.CameraControls
import app.livecaster.media.EngineCapabilities
import app.livecaster.media.EngineFailure
import app.livecaster.media.gl.SourceShape

/**
 * 映像と音の入口。端末のカメラとマイク（[DeviceInputs]）を、録画したファイルや生成した絵（[SyntheticInputs]）に差し替えられる。
 * 差し替えても、合成から先（GPU・符号化・送信・録画）は本物と同じものが動く。
 */
interface MediaInputs {
    val capabilities: EngineCapabilities

    /** 許可が足りなければ false。 */
    fun hasPermission(): Boolean

    /** 端末の向きに合わせて絵を回すか。 */
    val followsDeviceRotation: Boolean

    fun createVideo(facing: CameraFacing): FrameSource

    fun createMic(): MicSource
}

/** 映像の元へ頼む形。どれも途中で変わる。 */
data class FrameRequest(
    /** 配信の短辺（画素）。これより細かい絵は要らない。 */
    val shortSide: Int,
    val fps: Int,
    val controls: CameraControls,
    /** 前後のカメラを同時に使う。 */
    val concurrent: Boolean = false,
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

/** 音の元。48kHz・モノラル・16ビット。1つのスレッドから順に呼ぶ。 */
interface MicSource : AutoCloseable {
    /** @throws java.io.IOException 開けない（使われている・壊れている）。 */
    fun open()

    /** [buffer] がいっぱいになるまで待つ。false なら読めなくなった（呼ぶ側が閉じて開き直す）。 */
    fun read(buffer: ShortArray): Boolean

    /** 直前の [read] の先頭の音を拾った時刻。端末の起動からの経過（ナノ秒）。 */
    fun lastBlockStartNs(): Long

    override fun close()
}
