package app.livecaster.core.metrics

import app.livecaster.core.control.QualityState
import app.livecaster.core.control.ThermalStatus
import app.livecaster.core.profile.NetworkKind
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.io.OutputStream

/** 記録の1行。個人の情報・コメントの本文・配信キー・URL を入れない（書き出して他の人に見せるため）。 */
@Serializable
sealed interface LogRecord

/** 最初の1行。 */
@Serializable
@SerialName("header")
data class SessionHeader(
    val version: Int = VERSION,
    val sessionId: String,
    val startedAtEpochMs: Long,
    /** 例 `SM-A566B`・`iPhone12,3`。端末を特定できる番号は入れない。 */
    val deviceModel: String,
    val osVersion: String,
    val appVersion: String,
    /** 効いていた遠隔の設定の名前（`RemoteDecision.revision`）。 */
    val remoteRevision: String? = null,
    /** YouTube から受け取った数（視聴者数とコメントの件数）を消した後の記録。 */
    val withoutYouTube: Boolean = false,
) : LogRecord {
    companion object {
        const val VERSION = 1
    }
}

/** 1秒ごとの計測（F-14）。[atMs] は配信の開始からの経過。機種により取れない値は null のままにし、0 で埋めない。 */
@Serializable
@SerialName("sample")
data class MetricSample(
    val atMs: Long,
    val quality: QualityState,
    /** 直前の1秒に符号化器から出たコマ数。 */
    val encodedFps: Float,
    /** 直前の1秒に送れた量。 */
    val sentKbps: Int,
    val queuedMs: Long,
    /** 累計。合成・符号化が間に合わず落としたもの。 */
    val droppedByEncoder: Long,
    /** 累計。回線が足りず送信待ちから捨てたもの。 */
    val droppedByNetwork: Long,
    val connected: Boolean,
    val network: NetworkKind? = null,
    val thermalStatus: ThermalStatus? = null,
    val headroom: Float? = null,
    val batteryC: Float? = null,
    /** 0〜100。 */
    val batteryPercent: Int? = null,
    /** 電池の電流。放電が負。 */
    val batteryCurrentMa: Int? = null,
    val charging: Boolean? = null,
    /** アプリの処理時間の割合。1コアを使い切ると 100。 */
    val cpuPercent: Float? = null,
    val memoryMb: Int? = null,
    /** コメントの累計（間引く前）と、届いてから渡すまでの遅れの最大。 */
    val chatReceived: Long = 0,
    val chatLagMs: Long? = null,
    val viewers: Long? = null,
) : LogRecord

@Serializable
enum class MarkKind {
    STREAM_STARTED,
    STREAM_STOPPED,
    DISCONNECTED,
    RECONNECTED,
    QUALITY_CHANGED,
    RECORDING_STARTED,
    RECORDING_STOPPED,
    RECORDING_FAILED,
    CAMERA_SWITCHED,
    SCENE_CHANGED,
    CHAT_STOPPED,

    /** 熱と電池に効く機能を使い始めた・使い終えた。[SessionMark.detail] はその名前。何が動いていて熱くなったかを、後から引くため。 */
    FEATURE_ON,
    FEATURE_OFF,
    ERROR,
}

/** 起きたこと。[detail] は原因の名前など短い語だけ。 */
@Serializable
@SerialName("mark")
data class SessionMark(
    val atMs: Long,
    val kind: MarkKind,
    val detail: String = "",
) : LogRecord {
    /** 残してよい形にする。記録は人に見せるもの。例外の文などに混ざった URL（鍵が入っていることがある）を残さない。 */
    fun forRecord(): SessionMark = copy(detail = detail.replace(URL_IN_TEXT, "***").take(MAX_DETAIL_CHARS))
}

private const val MAX_DETAIL_CHARS = 80
private val URL_IN_TEXT = Regex("""\S*://\S*""")

/** 配信後のまとめ画面に出す数字。 */
@Serializable
data class SessionSummary(
    val header: SessionHeader,
    val durationMs: Long,
    val sampleCount: Long,
    val averageKbps: Int,
    val averageFps: Float,
    val disconnects: Int,
    val disconnectedMs: Long,
    val droppedByEncoder: Long,
    val droppedByNetwork: Long,
    val maxBatteryC: Float? = null,
    val batteryPercentUsed: Int? = null,
    /** SEVERE 以上だった時間。OS が熱の状態を返さない機種では null（0 分と区別する）。 */
    val severeMs: Long? = null,
    val peakViewers: Long? = null,
    val chatReceived: Long = 0,
)

/**
 * 配信1回の記録。
 *
 * - 1行に1つの [LogRecord] を JSON で足していく（JSON Lines）。24時間で約9万行になるので、**全部をメモリに持たない**
 * - 途中で落ちても、それまでの行は読める。最後の行が途中で切れていたら、その行だけ捨てる
 * - 書けない（空き容量が無い など）ときは黙って止まり、配信を止めない。[isHealthy] が false になる
 * - どのスレッドから呼んでもよく、呼んだスレッドでファイルに書かない
 */
interface SessionLog {
    val header: SessionHeader

    val isHealthy: Boolean

    fun append(sample: MetricSample)

    fun mark(mark: SessionMark)

    /** ここまでのまとめ。配信中にも呼べる。 */
    suspend fun summary(): SessionSummary

    /** 残りを書き終えて閉じる。以後の [append]・[mark] は無視する。 */
    suspend fun finish(): SessionSummary

    /** 1つの JSON（`{"header":…,"summary":…,"records":[…]}`）にして書き出す。[out] は閉じない。 */
    suspend fun export(out: OutputStream)
}
