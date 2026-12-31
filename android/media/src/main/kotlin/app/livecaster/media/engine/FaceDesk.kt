package app.livecaster.media.engine

import app.livecaster.core.control.QualityState
import app.livecaster.core.scene.CameraFacing
import app.livecaster.core.scene.EffectSettings
import app.livecaster.media.face.FaceBudget
import app.livecaster.media.face.FaceLook
import app.livecaster.media.face.FaceNets
import app.livecaster.media.face.LiteRtNets
import app.livecaster.media.gl.Compositor
import app.livecaster.media.gl.DrawItem
import app.livecaster.media.gl.FacePass
import app.livecaster.media.gl.GlApi

/**
 * 映像の本体から見た、顔の補正の入口。使う項目が1つも無いあいだは、検出のスレッドもモデルも GPU の置き場も持たない。
 * GL のスレッドだけから使う。
 */
internal class FaceDesk(
    private val gl: GlApi,
    private val compositor: Compositor,
    private val openNets: () -> FaceNets = ::LiteRtNets,
    /** 試験では、その場で動かす。null なら検出のスレッドを作る。 */
    private val work: (() -> FaceScout.Work)? = null,
) : AutoCloseable {
    private val budget = FaceBudget()
    private var scout: FaceScout? = null

    /** 検出の一式を持っているか。 */
    val active: Boolean get() = scout != null

    /** 開き直しても、顔を探すモデルを動かせなかった。 */
    val failed: Boolean get() = scout?.broken == true

    /** このコマの補正。使わなければ null で、持っていたものも返す。 */
    fun plan(settings: EffectSettings, quality: QualityState, nowMs: Long): FaceLook? {
        val look = budget.next(settings, quality, nowMs)
        if (look == null && scout != null) {
            close()
            compositor.releaseFaces()
        }
        return look
    }

    /** [item] に、いま映っている顔の補正を付ける。顔が無ければそのまま。 */
    fun put(item: DrawItem.Camera, look: FaceLook, atNs: Long): DrawItem.Camera {
        val finder = scout ?: (work?.let { FaceScout(gl, openNets, it()) } ?: FaceScout(gl, openNets)).also { scout = it }
        val faces = finder.look(item, compositor.facePainter(), atNs, look.lookupsPerSec)
        if (faces.isEmpty()) return item
        return DrawItem.Camera(
            item.texture, item.surfaceMatrix, item.source, item.deviceRotation, item.frame, item.opacity, item.cornerRadius,
            FacePass(look, faces),
        )
    }

    override fun close() {
        scout?.close()
        scout = null
    }

    companion object {
        /** 補正をかけるカメラ。2台のときは、配信する人の顔が映る前のカメラ（小窓でも、主の映像でも）だけにかける。 */
        fun <T : Any> corrected(main: T?, pip: T?, facing: (T) -> CameraFacing?): T? =
            if (pip != null && facing(pip) == CameraFacing.FRONT) pip else main
    }
}
