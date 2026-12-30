package app.livecaster.live

import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.encoded.VideoCodec
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.core.remote.Feature
import app.livecaster.core.remote.feature
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.scene.Stroke
import app.livecaster.core.scene.TextMotion
import app.livecaster.core.scene.TextStyle
import app.livecaster.media.EngineCapabilities
import app.livecaster.media.VideoMode
import app.livecaster.remote.RemoteConfig
import app.livecaster.store.AppSettings
import kotlinx.coroutines.CompletableDeferred

/** 配信中だけの操作。保存した場面には書かない。 */
data class StageNow(
    /** 使っている場面の代わりに映すもの（オープニング）。 */
    val sceneId: String? = null,
    /** カメラを放し、代わりの絵を出す（F-28）。 */
    val cameraOff: Boolean = false,
    /** 映像の上に、指で描いた線（F-23）。 */
    val drawing: List<Stroke> = emptyList(),
    /** 指で動かしている途中の小窓。離したら場面に書く。 */
    val pipFrame: Frame? = null,
)

/** 映像に渡す場面。端末・遠隔設定で使えないものを外し、[now] を重ねる。 */
fun SceneCollection.shown(now: StageNow, standbyImageId: String?, config: RemoteConfig, capabilities: EngineCapabilities): Scene {
    val base = scenes.firstOrNull { it.id == now.sceneId } ?: active
    val layers = buildList {
        for (layer in base.layers) {
            when {
                !layer.isAllowed(config, capabilities) -> Unit
                now.cameraOff && layer is Layer.Camera -> add(standby(layer, standbyImageId))
                now.cameraOff && layer is Layer.CameraPip -> Unit
                now.pipFrame != null && layer is Layer.CameraPip -> add(layer.copy(frame = now.pipFrame))
                layer is Layer.Text && !config.isOn(Feature.MOTION) -> add(layer.copy(motion = TextMotion.NONE))
                else -> add(layer)
            }
        }
        if (now.drawing.isNotEmpty() && config.isOn(Feature.DRAWING)) add(Layer.Drawing(id = LIVE_DRAWING, strokes = now.drawing))
    }
    return base.copy(layers = layers)
}

private fun Layer.isAllowed(config: RemoteConfig, capabilities: EngineCapabilities): Boolean =
    feature?.let(config::isOn) != false && (this !is Layer.CameraPip || capabilities.hasFrontAndBack)

/** カメラの代わりの絵。画像を選んでいなければ、真ん中に文字を出す。 */
private fun standby(camera: Layer.Camera, imageId: String?): Layer = if (imageId != null) {
    Layer.Image(id = camera.id, frame = camera.frame, visible = camera.visible, assetId = imageId)
} else {
    Layer.Text(
        id = camera.id,
        frame = Frame(0.05f, 0.46f, 0.9f, 0.1f),
        visible = camera.visible,
        text = STANDBY_TEXT,
        style = TextStyle(size = 0.06f, align = TextStyle.Align.CENTER, outlineColor = null),
    )
}

const val STANDBY_TEXT = "しばらくお待ちください"
private const val LIVE_DRAWING = "live-drawing"

/** H.265 で送るか。端末ができ、遠隔設定で止められていないときだけ（F-27）。 */
fun AppSettings.codecFor(config: RemoteConfig, capabilities: EngineCapabilities): VideoCodec {
    val wanted = VideoMode(VideoCodec.HEVC, quality.resolution, quality.fps)
    return if (hevc && config.isOn(Feature.HEVC) && wanted in capabilities.videoModes) VideoCodec.HEVC else VideoCodec.H264
}

/** 遠隔設定で高い画質が止められていたら、1080p・30コマまでに収める（F-27）。残してある設定は変えない。 */
fun AppSettings.limitedBy(config: RemoteConfig): AppSettings {
    if (config.isOn(Feature.HIGH_QUALITY)) return this
    val resolution = minOf(quality.resolution, Resolution.P1080)
    val fps = minOf(quality.fps, 30)
    if (resolution == quality.resolution && fps == quality.fps) return this
    val kbps = minOf(quality.videoBitrateKbps, AppSettings.defaultBitrateKbps(resolution, fps))
    return copy(quality = QualityTarget(resolution, fps, kbps))
}

/** 使うオープニング。向きが違う・場面が消えているときは流さない。 */
fun SceneCollection.openingFor(orientation: Orientation) =
    opening?.takeIf { it.sceneId != activeSceneId && scenes.any { s -> s.id == it.sceneId && s.orientation == orientation } }

/** 映像の形が決まるのを待つ。つなぐときに、送る方式を相手に告げるため。 */
class FormatWatch : EncodedFrameSink {
    private val known = CompletableDeferred<VideoFormat>()

    suspend fun await(): VideoFormat = known.await()

    override fun onVideoFormat(format: VideoFormat) {
        known.complete(format)
    }

    override fun onAudioFormat(format: AudioFormat) = Unit

    override fun onFrame(frame: EncodedFrame) = Unit
}
