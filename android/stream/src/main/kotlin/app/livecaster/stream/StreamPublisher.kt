package app.livecaster.stream

import app.livecaster.core.control.NetworkInput
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.youtube.Secret
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.StateFlow
import java.net.URI

/** 送り先。[streamKey] は秘密なので、文字にしても出ない。 */
data class PublishTarget(
    /** 既定は YouTube の RTMPS。試験では `rtmp://127.0.0.1:…` を使う。 */
    val url: String = YOUTUBE_RTMPS,
    val streamKey: Secret,
) {
    init {
        val scheme = runCatching { URI(url).scheme?.lowercase() }.getOrNull()
        require(scheme == "rtmps" || scheme == "rtmp") { "送り先は rtmps か rtmp" }
        require(streamKey.value.isNotBlank()) { "配信キーが空" }
    }

    /** 配信キーを URL の後ろにつないで貼る人がいるので、URL もサーバーの名前までしか出さない。 */
    override fun toString(): String = "PublishTarget(${runCatching { URI(url).host }.getOrNull() ?: "?"}, $streamKey)"

    companion object {
        const val YOUTUBE_RTMPS = "rtmps://a.rtmps.youtube.com:443/live2"
    }
}

/** 再接続の間隔。[initialDelayMs] から倍々に延ばし、[maxDelayMs] で頭打ち。 */
data class ReconnectPolicy(
    val initialDelayMs: Long = 1_000,
    val multiplier: Double = 2.0,
    val maxDelayMs: Long = 30_000,
    /** 0〜1。全端末が同時につなぎ直さないように、間隔をこの割合まで縮める。 */
    val jitter: Double = 0.2,
    /** これだけ続けてつながらなければあきらめる。null なら、利用者が終了するまで続ける。 */
    val giveUpAfterMs: Long? = null,
) {
    init {
        require(initialDelayMs in 1..maxDelayMs)
        require(multiplier >= 1.0)
        require(jitter in 0.0..1.0)
        require(giveUpAfterMs == null || giveUpAfterMs >= 600_000) { "再接続は10分以上続ける（F-01）" }
    }
}

enum class PublishFailure {
    /** 名前が引けない・届かない・切れた・時間切れ。再接続する。 */
    NETWORK,

    /** 証明書の確認に失敗した。フリー Wi-Fi のログイン画面などで起きるので、再接続は続ける。 */
    TLS,

    /** 相手が手順の途中で断った。鍵の間違い・使われている鍵。最初の接続なら [PublishState.Failed]、配信中なら再接続する。 */
    REJECTED,

    /** [ReconnectPolicy.giveUpAfterMs] を過ぎた。 */
    GAVE_UP,
}

/** 送信の状態。画面はこれだけを見て表示を決める。時刻は [app.livecaster.core.Clock.monotonicMs]。 */
sealed interface PublishState {
    data object Idle : PublishState

    /** 最初の接続の途中。 */
    data object Connecting : PublishState

    /** 送れている。[reconnects] は、この配信でつなぎ直した回数。 */
    data class Live(val sinceMs: Long, val reconnects: Int = 0) : PublishState

    /** 切れて（または最初の接続に失敗して）、つなぎ直している。[nextAttemptAtMs] が null なら、いま試している。 */
    data class Reconnecting(
        val lostAtMs: Long,
        val attempt: Int,
        val nextAttemptAtMs: Long?,
        val cause: PublishFailure,
    ) : PublishState

    /** 送信をやめた。もう一度 [StreamPublisher.start] を呼ぶまで動かない。 */
    data class Failed(val cause: PublishFailure) : PublishState
}

/** 送信の数。[bytesSent]・[droppedVideoFrames] は [StreamPublisher.start] からの累計で、再接続しても続きから数える。 */
data class PublishStats(
    val network: NetworkInput,
    val bytesSent: Long = 0,
    val droppedVideoFrames: Long = 0,
    /** 音は捨てない決まりなので、0 以外は不具合。長い切断のあいだに古い音を手放した分は数えない。 */
    val droppedAudioFrames: Long = 0,
)

/**
 * 符号化済みのデータを YouTube へ送る（F-01）。[EncodedFrameSink] として LiveEngine につなぐ。
 *
 * 実装が守ること:
 * - 形とフレームの受け取りは**待たない**。送信待ちに入れてすぐ返る。[start] の前・[stop] の後に届いたフレームは捨てる
 *   （形だけは覚えておく。符号化が先に動き出していても送れるように）
 * - 送信待ちが長くなったら、古い映像を次のキーフレームの手前まで捨てる（途中だけ抜くと絵が崩れるため）。音は捨てない
 * - 切れているあいだは送信待ちを溜め続けない（復帰したら、古い映像ではなく今の映像から送る）
 * - つながるたびに、形 → キーフレームの順に送り直す。キーフレームが要るときは [keyFrameRequests] に流す
 * - 切れたら [ReconnectPolicy] に従って、同じ送り先・同じ鍵へつなぎ直す。配信枠を終える操作はしない
 * - 時刻は再接続をまたいで戻らない
 * - 証明書の確認を省かない。配信キーを例外の文にもログにも出さない
 */
interface StreamPublisher : EncodedFrameSink, AutoCloseable {
    val state: StateFlow<PublishState>

    /** 1秒ごとに更新する。[PublishStats.network] はそのまま自動制御に渡せる。 */
    val stats: StateFlow<PublishStats>

    /** 受け取ったら LiveEngine の `requestKeyFrame` を呼ぶ。 */
    val keyFrameRequests: Flow<Unit>

    /** 送信を始める。すぐ返り、結果は [state] に出る。既に始まっていれば [IllegalStateException]。 */
    fun start(target: PublishTarget, policy: ReconnectPolicy = ReconnectPolicy())

    /** 回線が変わった（Wi-Fi ⇔ モバイル）・戻ったと OS が知らせたときに呼ぶ。待ち時間を飛ばしてすぐ試す。 */
    fun onNetworkChanged()

    /** 送信待ちを短い時間だけ送り切り、相手に終わりを告げて閉じる。[PublishState.Idle] に戻る。何度呼んでもよい。 */
    suspend fun stop()

    /** [stop] を待たずに、すべてを手放す。以後は使えない。 */
    override fun close()
}
