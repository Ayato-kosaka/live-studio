package app.livecaster.ui

import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.PointerEventTimeoutCancellationException
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.remote.Feature
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.live.LiveStatus
import app.livecaster.live.Stage
import app.livecaster.media.InsetMode
import app.livecaster.media.InsetState
import app.livecaster.media.PhotoReason
import app.livecaster.scene.PIP_WIDTH
import app.livecaster.scene.PipShape
import app.livecaster.scene.camera
import app.livecaster.scene.pip
import app.livecaster.scene.pipMoved
import app.livecaster.scene.pipSized
import app.livecaster.scene.pipSnapped
import app.livecaster.scene.shape
import app.livecaster.scene.shaped

/** 小窓の上での指の操作。 */
class InsetTouch(
    /** 配信中か。配信中は、ポケットや握り直しで動かないように、0.5秒押し続けてから動かす。 */
    val live: Boolean,
    val onSwap: () -> Unit,
    /** 動かしている途中。まだ残さない。 */
    val onMove: (Frame) -> Unit,
    val onDone: (Frame) -> Unit,
)

/** 映像の中の小窓に重ねる、目に見えない受け皿。動かしているあいだだけ枠を出す。 */
@Composable
fun BoxScope.InsetHandle(scene: Scene, touch: InsetTouch) {
    val pip = scene.pip?.takeIf { it.visible && !it.locked } ?: return
    val current by rememberUpdatedState(touch)
    val saved by rememberUpdatedState(pip.frame)
    var held by remember { mutableStateOf<Frame?>(null) }
    val name = if (scene.camera?.facing == CameraFacing.FRONT) "後ろのカメラの小窓" else "前のカメラの小窓"
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val width = constraints.maxWidth
        val height = constraints.maxHeight
        val frame = held ?: pip.frame
        Box(
            Modifier
                .offset(maxWidth * frame.x, maxHeight * frame.y)
                .size(maxWidth * frame.width, maxHeight * frame.height)
                .then(if (held != null) Modifier.border(2.dp, Palette.Accent, RoundedCornerShape(12.dp)) else Modifier)
                .semantics {
                    contentDescription = name
                    onClick("大きい映像と入れ替える") {
                        current.onSwap()
                        true
                    }
                }
                .pointerInput(width, height, scene.orientation) {
                    awaitEachGesture {
                        awaitFirstDown().consume()
                        var next = saved
                        var moved = Offset.Zero
                        var editing = false
                        if (current.live) {
                            val released = try {
                                withTimeout(HOLD_MS) {
                                    while (true) {
                                        val event = awaitPointerEvent()
                                        event.changes.forEach { moved += it.position - it.previousPosition }
                                        event.changes.forEach { it.consume() }
                                        if (event.changes.none { it.pressed }) break
                                    }
                                }
                                true
                            } catch (_: PointerEventTimeoutCancellationException) {
                                false
                            }
                            val still = moved.getDistance() < viewConfiguration.touchSlop
                            if (released || !still) {
                                if (still) current.onSwap()
                                // 引いただけの指は、離れるまで見送る。
                                while (!released && currentEvent.changes.any { it.pressed }) awaitPointerEvent()
                                return@awaitEachGesture
                            }
                            editing = true
                            held = next
                        }
                        moved = Offset.Zero
                        try {
                            while (true) {
                                val event = awaitPointerEvent()
                                val pan = event.calculatePan()
                                moved += pan
                                if (!editing && (moved.getDistance() > viewConfiguration.touchSlop || event.changes.size > 1)) editing = true
                                if (editing && event.changes.any { it.positionChanged() }) {
                                    next = next.pipSized(next.width * event.calculateZoom(), scene.orientation)
                                        .pipMoved(pan.x / width, pan.y / height)
                                    held = next
                                    current.onMove(next)
                                }
                                event.changes.forEach { it.consume() }
                                if (event.changes.none { it.pressed }) break
                            }
                            if (editing) current.onDone(next.pipSnapped(scene.orientation)) else current.onSwap()
                        } finally {
                            held = null
                        }
                    }
                },
        )
    }
}

/** 準備と配信中の映像に、小窓の操作を重ねる。 */
@Composable
fun BoxScope.InsetOver(model: AppViewModel, status: LiveStatus) {
    val scenes by model.scenes.collectAsStateWithLifecycle()
    val remote by model.remote.collectAsStateWithLifecycle()
    if (status.inset.mode == InsetMode.OFF || status.cameraOff || !remote.isOn(Feature.DUAL_CAMERA)) return
    InsetHandle(
        scenes.active,
        InsetTouch(
            live = status.stage == Stage.LIVE,
            onSwap = model.controller::flipCamera,
            onMove = model.controller::showPip,
            onDone = { frame -> model.controller.changePip { it.copy(frame = frame) } },
        ),
    )
}

private const val HOLD_MS = 500L

/** 小窓の形・大きさと、いまの出し方。[nowMs] は単調時計。 */
@Composable
fun InsetSettings(
    pip: Layer.CameraPip,
    orientation: Orientation,
    state: InsetState,
    nowMs: Long,
    /** 大きさを動かしている途中。まだ残さない。 */
    onMove: (Frame) -> Unit,
    onChange: (Layer.CameraPip) -> Unit,
    onRefresh: () -> Unit,
) {
    insetText(state, nowMs)?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = Palette.TextMuted) }
    insetAction(state)?.let { SecondaryButton(it, onClick = onRefresh, modifier = Modifier.fillMaxWidth()) }
    Choice(PipShape.entries, pip.shape(orientation), { onChange(pip.shaped(it, orientation)) }, enabled = !pip.locked, label = ::shapeText)
    var width by remember(pip.frame) { mutableStateOf(pip.frame.width) }
    LabeledSlider(
        "小窓の大きさ",
        width,
        {
            width = it
            onMove(pip.frame.pipSized(it, orientation))
        },
        range = PIP_WIDTH,
        enabled = !pip.locked,
        onFinished = { onChange(pip.copy(frame = pip.frame.pipSized(width, orientation))) },
    )
}

private fun shapeText(shape: PipShape) = when (shape) {
    PipShape.TALL -> "縦長"
    PipShape.SQUARE -> "四角"
    PipShape.WIDE -> "横長"
    PipShape.ROUND -> "丸"
}

/** 小窓がいまどう出ているか。何もしなくてよいときは null。 */
fun insetText(state: InsetState, nowMs: Long): String? = when (state.mode) {
    InsetMode.OFF, InsetMode.MOVING -> null
    InsetMode.CHECKING -> "2つのカメラを同時に使えるか、確かめています"
    InsetMode.SHOOTING -> "小窓の写真を撮っています"
    InsetMode.PHOTO -> listOfNotNull(photoText(state.reason) + if (state.reason == PhotoReason.WIDE) "1xに戻すと動きます。" else "", state.photoAtMs?.let { photoAge(nowMs - it) }).joinToString("\n")
}

private fun photoText(reason: PhotoReason?): String = when (reason) {
    PhotoReason.WIDE -> "広く写しているので、小窓は写真です。"
    PhotoReason.HEAT -> "端末が熱いため、小窓を写真にしています。冷めたら動く映像に戻します。"
    PhotoReason.COOLED -> "端末が冷めました。動く映像に戻せます。大きい映像が一瞬止まります。"
    PhotoReason.TROUBLE -> "2つのカメラを続けて使えなかったので、小窓は写真です。"
    PhotoReason.UNPROVEN -> "小窓は写真で出しています。この端末ではまだ確かめていません。次は、配信を始める前に小窓を入れてください。"
    PhotoReason.DEVICE, null -> "この端末は2つのカメラを同時に使えないので、小窓は写真です。"
}

/** 小窓が写真になっているときに、その場でできること。 */
enum class InsetFix(val label: String) { NORMAL_ZOOM("1xに戻す"), MOVE("動く映像に戻す"), SHOOT("撮り直す"), RECHECK("確かめ直す") }

class InsetNotice(val text: String, val fix: InsetFix?)

/** 小窓が写真になっているあいだ、準備と配信中の画面に出す理由と操作。出すことが無ければ null。 */
fun insetNotice(status: LiveStatus): InsetNotice? {
    val state = status.inset
    val reason = state.reason?.takeIf { state.mode == InsetMode.PHOTO } ?: return null
    val fix = when (reason) {
        PhotoReason.WIDE -> InsetFix.NORMAL_ZOOM
        PhotoReason.COOLED -> InsetFix.MOVE
        PhotoReason.HEAT, PhotoReason.UNPROVEN -> null
        PhotoReason.TROUBLE, PhotoReason.DEVICE -> when {
            status.stage == Stage.PREPARING -> InsetFix.RECHECK
            // 熱すぎるあいだは、押しても撮らない。
            status.quality?.thermalLevel == ThermalLevel.CRITICAL -> null
            else -> InsetFix.SHOOT
        }
    }
    val pause = if (fix == InsetFix.SHOOT) "撮り直すあいだ、映像が${pauseText(state.shotMs)}止まります。" else ""
    return InsetNotice(photoText(reason) + pause, fix)
}

@Composable
fun InsetNoticeBar(model: AppViewModel, notice: InsetNotice) {
    val controller = model.controller
    NoticeBar(notice.text, tone = NoticeTone.INFO, action = notice.fix?.label, onAction = {
        when (notice.fix) {
            InsetFix.NORMAL_ZOOM -> controller.setZoom(1f)
            InsetFix.MOVE, InsetFix.SHOOT -> controller.refreshInset()
            InsetFix.RECHECK -> controller.recheckInset()
            null -> Unit
        }
    })
}

private fun photoAge(ms: Long): String {
    val minutes = ms / 60_000
    return if (minutes < 1) "いま出ているのは、撮ったばかりの写真です" else "いま出ているのは、${minutes}分前の写真です"
}

/** 撮り直すあいだに映像が止まる長さ。この端末で測った値があるときだけ、秒で書く。 */
private fun pauseText(shotMs: Int?) = shotMs?.let { "約${"%.1f".format(it / 1_000f)}秒" } ?: "少し"

/** 押せる操作。 */
fun insetAction(state: InsetState): String? = when {
    state.mode != InsetMode.PHOTO -> null
    state.reason == PhotoReason.COOLED -> "動く映像に戻す"
    else -> "撮り直す（映像が${pauseText(state.shotMs)}止まります）"
}
