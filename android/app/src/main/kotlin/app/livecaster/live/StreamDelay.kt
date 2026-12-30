package app.livecaster.live

import app.livecaster.core.Clock
import app.livecaster.core.control.QualityConfig
import app.livecaster.stream.DelayedPublisher
import app.livecaster.stream.StreamPublisher
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers

/** 遅らせて送る（F-30）ときの、端末のメモリに合わせた決めごと。 */
object StreamDelay {
    /** 符号化済みのデータを溜める上限。アプリが使ってよい量の3分の1までにして、録画やコメントの分を残す。 */
    val maxBytes: Long = minOf(96_000_000L, Runtime.getRuntime().maxMemory() / 3)

    /** 音・つなぐときの前置きの分。 */
    private const val OTHER_KBPS = 200

    /** 遅らせないなら [publisher] のまま。溜める仕組みを作らない。 */
    fun wrap(publisher: StreamPublisher, clock: Clock, delayMs: Long, dispatcher: CoroutineDispatcher = Dispatchers.Default): StreamPublisher =
        if (delayMs == 0L) publisher else DelayedPublisher(publisher, clock, delayMs, maxBytes, dispatcher)

    /** [delayMs] のあいだ溜められる、映像のビットレートの上限。遅らせないなら null。 */
    fun maxVideoKbps(delayMs: Long): Int? =
        if (delayMs == 0L) null else (DelayedPublisher.maxKbps(delayMs, maxBytes) - OTHER_KBPS).coerceAtLeast(1_000)

    /** 溜めきれない画質で始めて、途中を捨て続けることが無いようにする。 */
    fun limit(config: QualityConfig, delayMs: Long): QualityConfig {
        val max = maxVideoKbps(delayMs) ?: return config
        if (config.target.videoBitrateKbps <= max) return config
        return config.copy(
            target = config.target.copy(videoBitrateKbps = max),
            startBitrateKbps = minOf(config.startBitrateKbps, max),
            minBitrateKbps = minOf(config.minBitrateKbps, max),
        )
    }
}
