package app.livecaster.input

import app.livecaster.core.companion.CompanionCommand
import app.livecaster.core.companion.CompanionStatus
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.remote.Feature
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCollection
import app.livecaster.core.scene.setLayerVisible
import app.livecaster.live.LiveController
import app.livecaster.live.LiveStatus
import app.livecaster.live.Stage
import app.livecaster.media.CameraCapabilities
import app.livecaster.media.RecordingState
import app.livecaster.scene.SceneRepository
import app.livecaster.scene.camera
import app.livecaster.scene.withScene
import app.livecaster.store.AppSettings
import app.livecaster.stream.PublishState
import app.livecaster.ui.layerName
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** リモコンからの頼みを、画面から押したときと同じ操作に直す。使えない頼みは黙って捨てる。 */
class CompanionControl(
    private val controller: LiveController,
    private val scenes: SceneRepository,
    private val unpin: () -> Unit,
    private val changeSettings: suspend ((AppSettings) -> AppSettings) -> Unit,
    private val scope: CoroutineScope,
) {
    fun apply(command: CompanionCommand) {
        val status = controller.status.value
        val camera = controller.activeCamera()
        when (command) {
            is CompanionCommand.MicMuted -> if (status.micMuted != command.muted) controller.toggleMute()
            is CompanionCommand.FrontCamera -> {
                val facing = scenes.collection.value.active.camera?.facing ?: return
                if ((facing == CameraFacing.FRONT) != command.front) controller.flipCamera()
            }
            is CompanionCommand.Zoom -> if (camera != null && command.zoom.isFinite()) controller.setZoom(command.zoom.coerceIn(camera.minZoom, camera.maxZoom))
            is CompanionCommand.Exposure -> if (camera != null && command.ev.isFinite()) controller.setExposure(command.ev.coerceIn(camera.minExposureEv, camera.maxExposureEv))
            is CompanionCommand.Torch -> if (camera?.hasTorch == true) controller.setTorch(command.on)
            is CompanionCommand.SwitchScene -> scope.launch {
                scenes.update { all ->
                    val wanted = all.scenes.firstOrNull { it.id == command.sceneId }
                    if (wanted?.orientation == all.active.orientation) all.copy(activeSceneId = command.sceneId) else all
                }
            }
            is CompanionCommand.ShowLayer -> scope.launch {
                scenes.update { all ->
                    if (all.active.pasted().any { it.id == command.layerId }) all.withScene(all.active.setLayerVisible(command.layerId, command.visible)) else all
                }
            }
            CompanionCommand.UnpinComment -> unpin()
            is CompanionCommand.BgmVolume -> if (command.volume.isFinite()) {
                scope.launch { changeSettings { it.copy(bgm = it.bgm.copy(volume = command.volume.coerceIn(0f, 1f))) } }
            }
            is CompanionCommand.Record -> if (status.stage == Stage.LIVE && (status.recording is RecordingState.On) != command.on) controller.toggleRecording()
            CompanionCommand.EndLive -> if (status.stage == Stage.LIVE) controller.end(completeBroadcast = true)
            is CompanionCommand.CameraOff -> controller.setCameraOff(command.off)
            is CompanionCommand.React -> if (status.stage == Stage.LIVE && controller.remote.value.isOn(Feature.MOTION)) controller.react(command.kind)
        }
    }
}

/** リモコンに見せる様子。配信キー・ウィジェットの URL・コメントの中身は入れない。 */
fun companionStatus(
    status: LiveStatus,
    scenes: SceneCollection,
    camera: CameraCapabilities?,
    settings: AppSettings,
    batteryPercent: Int?,
    commentPinned: Boolean,
    encodedFps: Float,
    nowMs: Long,
) = CompanionStatus(
    live = status.stage == Stage.LIVE,
    elapsedMs = status.startedAtMs?.let { (nowMs - it).coerceAtLeast(0) } ?: 0,
    reconnecting = status.stage == Stage.LIVE && status.publish !is PublishState.Live,
    micMuted = status.micMuted,
    cameraOff = status.cameraOff,
    frontCamera = scenes.active.camera?.facing == CameraFacing.FRONT,
    zoom = status.camera.zoom,
    minZoom = camera?.minZoom ?: 1f,
    maxZoom = camera?.maxZoom ?: 1f,
    exposureEv = status.camera.exposureEv,
    torch = status.camera.torch,
    recording = status.recording is RecordingState.On,
    bgmVolume = settings.bgm.volume.takeIf { settings.bgm.tracks.isNotEmpty() } ?: 0f,
    commentPinned = commentPinned,
    activeSceneId = scenes.activeSceneId,
    scenes = scenes.scenes.filter { it.orientation == scenes.active.orientation }.map { CompanionStatus.Item(it.id, it.name.take(MAX_NAME)) },
    layers = scenes.active.pasted().map { CompanionStatus.LayerItem(it.id, layerName(it).take(MAX_NAME), it.visible) },
    thermalLevel = status.quality?.thermalLevel ?: ThermalLevel.NORMAL,
    batteryPercent = batteryPercent,
    sentKbps = status.sentKbps,
    fps = Math.round(encodedFps),
    viewers = status.viewers,
)

/** 全面のカメラは貼り付けではない。消すと真っ黒になる。 */
private fun Scene.pasted(): List<Layer> = layers.filterNot { it is Layer.Camera && it.frame == Frame.FULL }

/** 長い文字の貼り付けを、1秒ごとに丸ごと送らない。 */
private const val MAX_NAME = 40
