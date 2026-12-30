package app.livecaster.scene

import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.updateLayer
import kotlin.math.abs

/** 小窓の形。[ratio] は、画面の上で見たときの幅 ÷ 高さ。 */
enum class PipShape(val ratio: Float, val cornerRadius: Float) {
    TALL(3f / 4, 0.15f),
    SQUARE(1f, 0.15f),
    WIDE(4f / 3, 0.15f),
    ROUND(1f, 1f),
}

/** 小窓の幅。画面の幅に対する割合。 */
val PIP_WIDTH = 0.15f..0.6f

/** 端から空ける幅。画面の短辺に対する割合（幅 412dp の画面で約 22dp）。 */
const val PIP_MARGIN = 0.053f

/** 横長の画面では、幅だけで決めると縦にはみ出す。 */
private const val PIP_MAX_HEIGHT = 0.8f

private val Orientation.aspect get() = if (this == Orientation.PORTRAIT) 9f / 16 else 16f / 9

fun Layer.CameraPip.shape(orientation: Orientation): PipShape {
    val ratio = frame.width * orientation.aspect / frame.height
    if (cornerRadius > 0.9f && abs(ratio - 1) < 0.1f) return PipShape.ROUND
    return PipShape.entries.filter { it != PipShape.ROUND }.minBy { abs(it.ratio - ratio) }
}

/** 中心を動かさずに形を替える。幅は保つ。 */
fun Layer.CameraPip.shaped(shape: PipShape, orientation: Orientation): Layer.CameraPip =
    copy(frame = frame.pipSized(frame.width, shape.ratio, orientation), cornerRadius = shape.cornerRadius)

/** 中心と縦横比を動かさずに、幅を [width] にする。 */
fun Frame.pipSized(width: Float, orientation: Orientation): Frame = pipSized(width, this.width * orientation.aspect / height, orientation)

private fun Frame.pipSized(width: Float, ratio: Float, orientation: Orientation): Frame {
    val heightPerWidth = orientation.aspect / ratio
    val w = minOf(width.coerceIn(PIP_WIDTH), PIP_MAX_HEIGHT / heightPerWidth)
    val h = w * heightPerWidth
    return copy(x = x + (this.width - w) / 2, y = y + (height - h) / 2, width = w, height = h).pipInside()
}

/** 指で動かした分だけずらす。画面の外へは出さない。 */
fun Frame.pipMoved(dx: Float, dy: Float): Frame = copy(x = x + dx, y = y + dy).pipInside()

private fun Frame.pipInside() = copy(x = x.coerceIn(0f, 1 - width), y = y.coerceIn(0f, 1 - height))

/** 指を離したときに、端から [PIP_MARGIN] の線の近くなら吸い付ける。 */
fun Frame.pipSnapped(orientation: Orientation): Frame {
    val short = PIP_MARGIN
    val long = PIP_MARGIN * minOf(orientation.aspect, 1 / orientation.aspect)
    val portrait = orientation == Orientation.PORTRAIT
    return copy(
        x = snap(x, width, if (portrait) short else long),
        y = snap(y, height, if (portrait) long else short),
    )
}

private fun snap(at: Float, size: Float, margin: Float): Float {
    val far = 1 - margin - size
    return when {
        at <= margin * 2 -> margin
        at >= far - margin -> far
        else -> at
    }
}

/** 場面の中の小窓を変える。固定してあれば変えない。 */
fun Scene.changePip(change: (Layer.CameraPip) -> Layer.CameraPip): Scene {
    val pip = pip?.takeUnless { it.locked } ?: return this
    return updateLayer(pip.id) { change(it as Layer.CameraPip) }
}
