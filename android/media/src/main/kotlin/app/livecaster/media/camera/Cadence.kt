package app.livecaster.media.camera

import kotlin.math.abs

/** 撮った時刻の並びから、コマの数と、間隔のそろい方を見る。 */
internal class CadenceMeter {
    private val gapsNs = ArrayList<Long>()
    private var lastNs: Long? = null

    /** [skipped] は、描く側が遅れて見なかったコマの数。カメラは出しているので、抜けとは数えない。 */
    fun add(timestampNs: Long, skipped: Int = 0) {
        val last = lastNs
        lastNs = timestampNs
        if (last == null || timestampNs <= last) return
        repeat(skipped + 1) { gapsNs += (timestampNs - last) / (skipped + 1) }
    }

    fun result(targetFps: Int): Cadence? {
        if (gapsNs.size < MIN_GAPS) return null
        val targetNs = 1_000_000_000L / targetFps
        return Cadence(
            fps = gapsNs.size * 1e9f / gapsNs.sum(),
            uneven = gapsNs.count { abs(it - targetNs) > targetNs * TOLERANCE }.toFloat() / gapsNs.size,
            longestMs = gapsNs.max() / 1_000_000,
        )
    }

    private companion object {
        const val MIN_GAPS = 5

        /** この割合を超えてずれたコマは、間隔がそろっていないとみなす。30コマなら 33ms に対して約12ms。 */
        const val TOLERANCE = 0.35f
    }
}

internal data class Cadence(
    val fps: Float,
    /** 頼んだ間隔からずれたコマの割合。0 なら全部そろっている。 */
    val uneven: Float,
    val longestMs: Long,
) {
    /** 頼んだコマ数が、そろった間隔で届いている。 */
    fun keeps(targetFps: Int) = fps >= targetFps * 0.95f && uneven <= 0.05f && longestMs <= 3_000L / targetFps

    /** そろってはいないが、止まらずに届いている。 */
    val flows get() = fps >= 12f && longestMs <= 500
}
