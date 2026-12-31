package app.livecaster.core.metrics

import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.profile.NetworkKind

/** 1分にまとめた計測（`session_minute` の1行）。1秒ごとの細かい値は [SessionLog] に残る。 */
data class MeasuredMinute(
    /** 0から数える。 */
    val index: Int,
    val sampleCount: Int,
    val connectedSec: Int,
    val averageKbps: Int,
    val averageFps: Double,
    val maxQueuedMs: Long,
    /** この1分に落とした枚数。累計ではない。 */
    val droppedByEncoder: Long,
    val droppedByNetwork: Long,
    /** その分の終わりの値。 */
    val resolution: Resolution,
    val targetFps: Int,
    /** その分でいちばん高い段。 */
    val thermalLevel: ThermalLevel,
    val maxBatteryC: Float?,
    val batteryPercent: Int?,
    val averageCpuPercent: Double?,
    val maxMemoryMb: Int?,
    val network: NetworkKind?,
)

/** 1秒ごとの計測を、1分ずつにまとめる。1つのスレッドから使う。 */
class MinuteRecorder {
    private var index = 0
    private val samples = ArrayList<MetricSample>(SECONDS)
    private val byEncoder = Dropped()
    private val byNetwork = Dropped()

    /** 累計から、その分に増えた数を出す。映像を作り直すと、累計は 0 に戻る。 */
    private class Dropped {
        private var last = 0L
        private var inMinute = 0L

        fun add(total: Long) {
            inMinute += if (total >= last) total - last else total
            last = total
        }

        fun take() = inMinute.also { inMinute = 0 }
    }

    /** 分が変わったら、終わった分を返す。 */
    fun accept(sample: MetricSample): MeasuredMinute? {
        // 端末が眠っていたあとの1件が、とんでもない先の分になっても、行の番号が負や桁あふれにならないように切る。
        val at = (sample.atMs.coerceIn(0, MAX_MS) / MINUTE_MS).toInt()
        val done = if (at != index) takeMinute() else null
        index = at
        samples += sample
        byEncoder.add(sample.droppedByEncoder)
        byNetwork.add(sample.droppedByNetwork)
        return done
    }

    /** 途中の分。1件も無ければ null。 */
    fun finish(): MeasuredMinute? = takeMinute()

    private fun takeMinute(): MeasuredMinute? {
        val last = samples.lastOrNull() ?: return null
        val connected = samples.filter { it.connected }
        val cpu = samples.mapNotNull { it.cpuPercent }.filter { it.isFinite() }
        val fps = samples.map { it.encodedFps }.filter { it.isFinite() }
        val minute = MeasuredMinute(
            index = index,
            sampleCount = samples.size,
            connectedSec = connected.size,
            averageKbps = if (connected.isEmpty()) 0 else (connected.sumOf { it.sentKbps.toLong() } / connected.size).toInt(),
            averageFps = if (fps.isEmpty()) 0.0 else fps.average(),
            maxQueuedMs = samples.maxOf { it.queuedMs },
            droppedByEncoder = byEncoder.take(),
            droppedByNetwork = byNetwork.take(),
            resolution = last.quality.resolution,
            targetFps = last.quality.fps,
            thermalLevel = samples.maxOf { it.quality.thermalLevel },
            maxBatteryC = samples.mapNotNull { it.batteryC }.filter { it.isFinite() }.maxOrNull(),
            batteryPercent = samples.lastOrNull { it.batteryPercent != null }?.batteryPercent,
            averageCpuPercent = if (cpu.isEmpty()) null else cpu.average(),
            maxMemoryMb = samples.mapNotNull { it.memoryMb }.maxOrNull(),
            network = samples.lastOrNull { it.network != null }?.network,
        )
        samples.clear()
        return minute
    }

    private companion object {
        const val SECONDS = 60
        const val MINUTE_MS = 60_000L
        const val MAX_MS = 365L * 24 * 60 * MINUTE_MS
    }
}

/** 1分ごとの反応（`youtube_minute` の1行）。YouTube から得た値なので、28日で消す。 */
data class ReactionMinute(val index: Int, val viewersMax: Long? = null, val likesLast: Long? = null, val chatCount: Long = 0)

/**
 * 視聴者数・高評価・コメントの件数を、1分ずつ数える。本文と投稿した人は持たない。1つのスレッドから使う。
 *
 * コメントは投稿された時刻の分に数えるので、遅れて届くと、もう書いた分の数が増える。増えた分だけを [takeChanged] で渡す。
 */
class ReactionRecorder(private val startedAtEpochMs: Long) {
    private val minutes = HashMap<Int, ReactionMinute>()
    private val changed = LinkedHashSet<Int>()

    fun accept(events: List<ChatEvent>, nowEpochMs: Long) {
        for (event in events) {
            if (event !is ChatEvent.Text && event !is ChatEvent.Support) continue
            if (event.publishedAtMs < startedAtEpochMs - SessionInsights.SLACK_MS) continue
            change(minOf(event.publishedAtMs, nowEpochMs)) { it.copy(chatCount = it.chatCount + 1) }
        }
    }

    /** null は「分からない」なので、前の値を消さない。 */
    fun statistics(atEpochMs: Long, viewers: Long?, likes: Long?) {
        if (viewers == null && likes == null) return
        change(atEpochMs) { now ->
            now.copy(
                viewersMax = if (viewers == null) now.viewersMax else maxOf(now.viewersMax ?: viewers, viewers),
                likesLast = likes ?: now.likesLast,
            )
        }
    }

    /** 前に呼んでから変わった分。値はその分の合計で、差ではない。 */
    fun takeChanged(): List<ReactionMinute> = changed.map(minutes::getValue).also { changed.clear() }

    private fun change(atEpochMs: Long, change: (ReactionMinute) -> ReactionMinute) {
        val index = ((atEpochMs - startedAtEpochMs).coerceIn(0, MAX_MS) / MINUTE_MS).toInt()
        minutes[index] = change(minutes[index] ?: ReactionMinute(index))
        changed += index
    }

    private companion object {
        const val MINUTE_MS = 60_000L
        const val MAX_MS = 30L * 24 * 60 * MINUTE_MS
    }
}
