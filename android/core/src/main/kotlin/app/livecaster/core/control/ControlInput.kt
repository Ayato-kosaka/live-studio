package app.livecaster.core.control

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * OS が知らせる熱の状態。Android の `PowerManager.THERMAL_STATUS_*` と同じ段。iOS は次の対応で読み替える:
 *
 * | iOS `ProcessInfo.thermalState` | ここ | iOS カメラの `systemPressureState.level` | ここ |
 * |---|---|---|---|
 * | nominal | NONE | nominal | NONE |
 * | fair | LIGHT | fair | LIGHT |
 * | serious | SEVERE | serious | SEVERE |
 * | critical | CRITICAL | critical | CRITICAL |
 * | | | shutdown | SHUTDOWN |
 */
@Serializable
enum class ThermalStatus { NONE, LIGHT, MODERATE, SEVERE, CRITICAL, EMERGENCY, SHUTDOWN }

/** 自動制御への入力。[atMs] は [app.livecaster.core.Clock.monotonicMs]。同じ値か、前より大きい値だけを渡す。 */
@Serializable
sealed interface ControlInput {
    val atMs: Long
}

/** 熱の入力。取れないものは null（機種により返らない。NaN は null に直して渡す）。目安は10秒に1回と、OS が段の変化を知らせたとき。 */
@Serializable
@SerialName("thermal")
data class ThermalInput(
    override val atMs: Long,
    val status: ThermalStatus? = null,
    /** 10秒先の予測。1.0 が SEVERE の境目（Android だけ）。 */
    val headroom: Float? = null,
    val batteryC: Float? = null,
    /** カメラの圧力（iOS だけ）。 */
    val cameraStatus: ThermalStatus? = null,
) : ControlInput

/** 送信の状況。1秒に1回。再接続の途中も渡す（[connected] = false）。 */
@Serializable
@SerialName("network")
data class NetworkInput(
    override val atMs: Long,
    val connected: Boolean,
    /** 送信待ちのうち、いちばん古いものからいちばん新しいものまでの長さ。 */
    val queuedMs: Long,
    val queuedBytes: Long,
    /** 直前の1秒に実際に送れた量。 */
    val sentKbps: Int,
    /** 送信を始めてから捨てた映像フレームの累計。 */
    val droppedVideoFrames: Long = 0,
) : ControlInput

/** 時刻だけを進める。新しい測定が無くても、回復の60秒を数えるために使う。 */
@Serializable
@SerialName("tick")
data class TickInput(override val atMs: Long) : ControlInput
