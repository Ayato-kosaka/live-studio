package app.livecaster.core.metrics

import app.livecaster.core.control.ThermalStatus

/** 記録を1行ずつ受け取って [SessionSummary] を作る。行を持たないので、24時間でも使うメモリは変わらない。 */
class SummaryAccumulator(private val header: SessionHeader) {
    private var lastAtMs = 0L
    private var samples = 0L
    private var fpsTotal = 0.0
    private var connectedSamples = 0L
    private var kbpsTotal = 0L
    private var previous: MetricSample? = null
    private var everConnected = false
    private var disconnectsBySample = 0
    private var disconnectsByMark = 0
    private var disconnectedMs = 0L
    private var droppedByEncoder = 0L
    private var droppedByNetwork = 0L
    private var maxBatteryC: Float? = null
    private var firstPercent: Int? = null
    private var lastPercent: Int? = null
    private var severeMs: Long? = null
    private var peakViewers: Long? = null
    private var chatReceived = 0L

    fun add(record: LogRecord) {
        when (record) {
            is SessionHeader -> Unit
            is SessionMark -> {
                lastAtMs = maxOf(lastAtMs, record.atMs)
                if (record.kind == MarkKind.DISCONNECTED) disconnectsByMark++
            }
            is MetricSample -> addSample(record)
        }
    }

    private fun addSample(sample: MetricSample) {
        val before = previous
        previous = sample
        lastAtMs = maxOf(lastAtMs, sample.atMs)
        samples++
        fpsTotal += sample.encodedFps
        // 記録が飛んだ（端末が眠った など）間のことは分からないので、続いていたとはみなさない。
        val elapsed = before?.let { (sample.atMs - it.atMs).coerceIn(0, MAX_GAP_MS) } ?: 0

        if (sample.connected) {
            everConnected = true
            connectedSamples++
            kbpsTotal += sample.sentKbps
        } else if (everConnected) {
            disconnectedMs += elapsed
            if (before?.connected == true) disconnectsBySample++
        }
        droppedByEncoder = maxOf(droppedByEncoder, sample.droppedByEncoder)
        droppedByNetwork = maxOf(droppedByNetwork, sample.droppedByNetwork)
        sample.batteryC?.let { maxBatteryC = maxOf(maxBatteryC ?: it, it) }
        sample.batteryPercent?.let {
            firstPercent = firstPercent ?: it
            lastPercent = it
        }
        sample.thermalStatus?.let {
            severeMs = (severeMs ?: 0) + if (it >= ThermalStatus.SEVERE) elapsed else 0
        }
        sample.viewers?.let { peakViewers = maxOf(peakViewers ?: it, it) }
        chatReceived = maxOf(chatReceived, sample.chatReceived)
    }

    fun summary(): SessionSummary {
        val first = firstPercent
        val last = lastPercent
        return SessionSummary(
            header = header,
            durationMs = lastAtMs,
            sampleCount = samples,
            // 切れていた間を入れると、つながっていた間の画質が分からなくなる。切れた長さは別の欄にある。
            averageKbps = if (connectedSamples == 0L) 0 else (kbpsTotal / connectedSamples).toInt(),
            averageFps = if (samples == 0L) 0f else (fpsTotal / samples).toFloat(),
            // 1秒より短い途切れは計測の行に出ないので、印の数と比べて多い方を採る。
            disconnects = maxOf(disconnectsBySample, disconnectsByMark),
            disconnectedMs = disconnectedMs,
            droppedByEncoder = droppedByEncoder,
            droppedByNetwork = droppedByNetwork,
            maxBatteryC = maxBatteryC,
            // 充電しながらで増えたときは、使った量を 0 とする。
            batteryPercentUsed = if (first == null || last == null) null else (first - last).coerceAtLeast(0),
            severeMs = severeMs,
            peakViewers = peakViewers,
            chatReceived = chatReceived,
        )
    }

    private companion object {
        const val MAX_GAP_MS = 5_000L
    }
}
