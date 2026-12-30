package app.livecaster.media.camera

import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Scene
import app.livecaster.media.CameraControls
import app.livecaster.media.ManualExposureRange
import kotlin.math.abs
import kotlin.math.roundToInt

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

    /**
     * 届いた絵の1点 ([x], [y]) を、センサーの上の四角（左・上・右・下）に直す。ピントと明るさを合わせる範囲に使う。
     * [area] は、いま写っている範囲（左・上・右・下）。[streamAspect] は、横長に置いたときの絵の縦横比。
     */
    fun meteringArea(area: IntArray, streamAspect: Float, sensorOrientation: Int, mirrored: Boolean, x: Float, y: Float): IntArray {
        val ux = if (mirrored) 1 - x else x
        // 絵は、センサーの向きを時計回りに sensorOrientation 度回して立ててある。それを戻す。
        val (bx, by) = when (Math.floorMod(sensorOrientation, 360)) {
            90 -> y to 1 - ux
            180 -> 1 - ux to 1 - y
            270 -> 1 - y to ux
            else -> ux to y
        }
        val (left, top, right, bottom) = area
        val fullW = (right - left).toFloat()
        val fullH = (bottom - top).toFloat()
        // センサーと絵の縦横比が違えば、真ん中を軸に、はみ出す側が切られている。
        val w = minOf(fullW, fullH * streamAspect)
        val h = minOf(fullH, fullW / streamAspect)
        val half = minOf(w, h) * METERING_SIZE / 2
        val cx = (left + (fullW - w) / 2 + bx * w).coerceIn(left + half, right - half)
        val cy = (top + (fullH - h) / 2 + by * h).coerceIn(top + half, bottom - half)
        return intArrayOf((cx - half).roundToInt(), (cy - half).roundToInt(), (cx + half).roundToInt(), (cy + half).roundToInt())
    }

    /** 短辺に対する、合わせる範囲の大きさ。小さすぎると、のっぺりした所で合わない。 */
    private const val METERING_SIZE = 0.15f

    private fun PixelSize.pixels() = width.toLong() * height
}

/** ISO とシャッターの速さ。 */
internal data class Exposure(val iso: Int, val shutterNs: Long) {
    companion object {
        /** 自動の値がまだ分からないうちに手動にされたときの、屋内でも屋外でも真っ黒にはならない値。 */
        private val FALLBACK = Exposure(iso = 200, shutterNs = 1_000_000_000L / 100)

        /**
         * 手で決めた値から、実際に使う組を作る。どちらも決めていなければ null（自動）。
         * [auto] は、自動だったときの最後の値。1コマより長いシャッターは、コマ数が落ちるので使わない。
         */
        fun manual(controls: CameraControls, range: ManualExposureRange?, auto: Exposure?, fps: Int): Exposure? {
            if (range == null || (controls.iso == null && controls.shutterNs == null)) return null
            val base = auto ?: FALLBACK
            val slowest = minOf(range.shutterNs.last, 1_000_000_000L / fps).coerceAtLeast(range.shutterNs.first)
            return Exposure(
                iso = (controls.iso ?: base.iso).coerceIn(range.iso),
                shutterNs = (controls.shutterNs ?: base.shutterNs).coerceIn(range.shutterNs.first, slowest),
            )
        }
    }
}
