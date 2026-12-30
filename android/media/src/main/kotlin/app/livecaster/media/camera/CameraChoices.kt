package app.livecaster.media.camera

import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Scene
import kotlin.math.abs

/** 場面に合わせて、どのカメラを開くか。 */
internal data class CameraPlan(val main: CameraFacing?, val pip: CameraFacing?) {
    val open: Set<CameraFacing> get() = setOfNotNull(main, pip)

    companion object {
        /** [available] に無いカメラは開かない。小窓は、前後同時に対応した端末だけ（F-04）。 */
        fun of(scene: Scene?, available: Set<CameraFacing>, together: Boolean): CameraPlan {
            val layers = scene?.layers.orEmpty().filter { it.visible && it.opacity > 0f }
            val wanted = layers.firstNotNullOfOrNull { it as? Layer.Camera }?.facing
            val main = wanted?.let { if (it in available) it else available.firstOrNull() }
            val pip = if (together && main != null && layers.any { it is Layer.CameraPip }) {
                main.opposite().takeIf { it in available }
            } else {
                null
            }
            return CameraPlan(main, pip)
        }
    }
}

internal fun CameraFacing.opposite() = if (this == CameraFacing.BACK) CameraFacing.FRONT else CameraFacing.BACK

internal data class PixelSize(val width: Int, val height: Int)

internal data class FpsRange(val min: Int, val max: Int)

/** カメラの一覧から、熱がいちばん少なくて足りるものを選ぶ計算。 */
internal object CameraChoices {
    /** 配信より細かすぎる絵は、読み出しと加工の熱になるだけなので選ばない。16:9 を優先し、足りるうちの最小。 */
    fun size(available: List<PixelSize>, shortSide: Int): PixelSize? {
        val wide = available.filter { abs(it.width * 9 - it.height * 16) <= it.height }
        val enough = { list: List<PixelSize> -> list.filter { it.height >= shortSide }.minByOrNull { it.pixels() } }
        return enough(wide)
            ?: wide.maxByOrNull { it.pixels() }
            ?: enough(available)
            ?: available.maxByOrNull { it.pixels() }
    }

    /**
     * 使わないコマを撮らない。ちょうどの固定が最優先。
     * 無ければ、上限が足りるうちでいちばん低いもの（余りは後で間引く）、その中で下限の高いもの（暗い所でコマが落ちにくい）。
     */
    fun fps(available: List<FpsRange>, fps: Int): FpsRange? =
        available.filter { it.max >= fps }.minWithOrNull(compareBy({ it.max }, { -it.min }))
            ?: available.maxWithOrNull(compareBy({ it.max }, { it.min }))

    /** 倍率を指定できない古い端末（Android 10）で使う、センサーの切り出し範囲。左・上・右・下。 */
    fun cropForZoom(sensorW: Int, sensorH: Int, zoom: Float): IntArray {
        val w = (sensorW / zoom.coerceAtLeast(1f)).toInt()
        val h = (sensorH / zoom.coerceAtLeast(1f)).toInt()
        val left = (sensorW - w) / 2
        val top = (sensorH - h) / 2
        return intArrayOf(left, top, left + w, top + h)
    }

    private fun PixelSize.pixels() = width.toLong() * height
}
