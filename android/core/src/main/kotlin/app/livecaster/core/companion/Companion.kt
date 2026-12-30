package app.livecaster.core.companion

import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.scene.ReactionKind
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * リモコン（F-19）から配信中の端末への頼み。JSON の形は iOS と同じ（`testdata/companion/`）で、Android から iPhone も操作できる。
 *
 * 「いまと逆にする」という頼みは作らない。届くのが遅れて2回押されても、押した人の思ったとおりになるように、いつも行き先の値を送る。
 * 使えない頼み（無い場面・対応していない倍率など）は、受けた側が黙って捨てる。配信は止めない。
 */
@Serializable
sealed interface CompanionCommand {
    @Serializable
    @SerialName("micMuted")
    data class MicMuted(val muted: Boolean) : CompanionCommand

    /** カメラを止めて、待機の絵に替える。 */
    @Serializable
    @SerialName("cameraOff")
    data class CameraOff(val off: Boolean) : CompanionCommand

    @Serializable
    @SerialName("frontCamera")
    data class FrontCamera(val front: Boolean) : CompanionCommand

    @Serializable
    @SerialName("zoom")
    data class Zoom(val zoom: Float) : CompanionCommand

    @Serializable
    @SerialName("exposure")
    data class Exposure(val ev: Float) : CompanionCommand

    @Serializable
    @SerialName("torch")
    data class Torch(val on: Boolean) : CompanionCommand

    @Serializable
    @SerialName("switchScene")
    data class SwitchScene(val sceneId: String) : CompanionCommand

    /** いまの場面の貼り付けを、出す・隠す。 */
    @Serializable
    @SerialName("showLayer")
    data class ShowLayer(val layerId: String, val visible: Boolean) : CompanionCommand

    @Serializable
    @SerialName("unpinComment")
    data object UnpinComment : CompanionCommand

    /** 0 で止める。曲は、配信中の端末で選んでおいたもの。 */
    @Serializable
    @SerialName("bgmVolume")
    data class BgmVolume(val volume: Float) : CompanionCommand

    @Serializable
    @SerialName("react")
    data class React(val kind: ReactionKind) : CompanionCommand

    @Serializable
    @SerialName("record")
    data class Record(val on: Boolean) : CompanionCommand

    /** 配信を終える。リモコンの側で1度確かめてから送る。 */
    @Serializable
    @SerialName("endLive")
    data object EndLive : CompanionCommand
}

/** 配信中の端末からリモコンへ、変わったときと1秒ごとに送る、いまの様子。秘密（配信キー・ウィジェットの URL）とコメントの中身は入れない。 */
@Serializable
data class CompanionStatus(
    val live: Boolean,
    /** 配信を始めてからの長さ。始めていなければ 0。 */
    val elapsedMs: Long = 0,
    val reconnecting: Boolean = false,
    val micMuted: Boolean = false,
    val cameraOff: Boolean = false,
    val frontCamera: Boolean = false,
    val zoom: Float = 1f,
    val minZoom: Float = 1f,
    val maxZoom: Float = 1f,
    val exposureEv: Float = 0f,
    val torch: Boolean = false,
    val recording: Boolean = false,
    val bgmVolume: Float = 0f,
    val commentPinned: Boolean = false,
    val activeSceneId: String? = null,
    val scenes: List<Item> = emptyList(),
    /** いまの場面の貼り付け。 */
    val layers: List<LayerItem> = emptyList(),
    val thermalLevel: ThermalLevel = ThermalLevel.NORMAL,
    val batteryPercent: Int? = null,
    val sentKbps: Int = 0,
    val fps: Int = 0,
    val viewers: Long? = null,
) {
    @Serializable
    data class Item(val id: String, val name: String)

    @Serializable
    data class LayerItem(val id: String, val name: String, val visible: Boolean)
}
