package app.livecaster.live

import app.livecaster.core.control.NetworkInput
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.control.ThermalStatus
import app.livecaster.core.profile.NetworkKind
import app.livecaster.core.profile.NetworkOutcome
import app.livecaster.core.profile.SessionOutcome
import app.livecaster.core.scene.EffectSettings
import app.livecaster.device.DeviceState

/** 配信1回から、次の調整の材料（仕様5章）を集める。24時間続いてもメモリが増えないように、送れた量は幅ごとの秒数だけを持つ。 */
class OutcomeTracker(
    private val startedAtEpochMs: Long,
    private val startedAtMs: Long,
    private val target: QualityTarget,
    start: DeviceState,
) {
    private val startBatteryC = start.batteryC
    private val charging = start.charging == true
    private var maxBatteryC = start.batteryC
    private var maxLevel = ThermalLevel.NORMAL
    private val secondsToLevel = sortedMapOf<ThermalLevel, Long>()
    private var batteryCAtSevere: Float? = null
    private val networks = mutableMapOf<NetworkKind, Rates>()
    private var lastQueuedMs = 0L

    /** 1秒ごとに呼ぶ。 */
    fun add(network: NetworkInput, quality: QualityState, device: DeviceState) {
        device.batteryC?.let { maxBatteryC = maxOf(maxBatteryC ?: it, it) }
        if (quality.thermalLevel > maxLevel) {
            maxLevel = quality.thermalLevel
            secondsToLevel[quality.thermalLevel] = (network.atMs - startedAtMs) / 1000
        }
        if (batteryCAtSevere == null && (device.thermal ?: ThermalStatus.NONE) >= ThermalStatus.SEVERE) {
            batteryCAtSevere = device.batteryC
        }
        val kind = device.network
        if (network.connected && kind != null) {
            val rates = networks.getOrPut(kind) { Rates() }
            rates.seconds++
            // 送信待ちが増えているあいだの量は、回線に無理をさせた値なので実績に入れない。
            if (network.queuedMs <= maxOf(lastQueuedMs, STEADY_QUEUE_MS)) rates.add(network.sentKbps)
        }
        lastQueuedMs = network.queuedMs
    }

    fun outcome(endedAtMs: Long, sceneId: String?, effects: EffectSettings) = SessionOutcome(
        startedAtEpochMs = startedAtEpochMs,
        durationSec = (endedAtMs - startedAtMs) / 1000,
        target = target,
        startBatteryC = startBatteryC,
        maxBatteryC = maxBatteryC,
        charging = charging,
        maxThermalLevel = maxLevel,
        secondsToLevel = secondsToLevel.toMap(),
        batteryCAtSevere = batteryCAtSevere,
        networks = networks.mapNotNull { (kind, rates) ->
            rates.lowTenPercent()?.let { NetworkOutcome(kind, rates.seconds, it) }
        },
        sceneId = sceneId,
        effects = effects,
    )

    private class Rates {
        var seconds = 0L
        private val buckets = sortedMapOf<Int, Long>()
        private var count = 0L

        fun add(kbps: Int) {
            buckets.merge(kbps / BUCKET_KBPS, 1L, Long::plus)
            count++
        }

        fun lowTenPercent(): Int? {
            if (count == 0L) return null
            val rank = (count + 9) / 10
            var seen = 0L
            for ((bucket, n) in buckets) {
                seen += n
                if (seen >= rank) return bucket * BUCKET_KBPS
            }
            return null
        }
    }

    private companion object {
        const val BUCKET_KBPS = 100
        const val STEADY_QUEUE_MS = 1_000L
    }
}
