package app.livecaster.core.profile

import app.livecaster.core.control.ControlInput
import app.livecaster.core.control.NetworkInput
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.ThermalInput
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.control.ThermalStatus
import app.livecaster.core.control.TickInput
import app.livecaster.core.scene.EffectSettings

/**
 * 配信中の入力と自動制御の結果から、配信1回ぶんの [SessionOutcome] を作る。純粋な計算で、使うメモリは配信の長さによらない。
 *
 * 自動制御に渡した入力を、返ってきた状態と一緒にそのまま [accept] に渡し、終わったら [finish] を呼ぶ。
 * 呼ぶ側が1つのスレッドから順に呼ぶ。
 */
class OutcomeRecorder(
    private val startedAtMs: Long,
    private val startedAtEpochMs: Long,
    private val target: QualityTarget,
    private val charging: Boolean = false,
) {
    private var startBatteryC: Float? = null
    private var maxBatteryC: Float? = null
    private var batteryCAtSevere: Float? = null
    private var severeSeen = false
    private var maxLevel = ThermalLevel.NORMAL
    private val secondsToLevel = linkedMapOf<ThermalLevel, Long>()
    private val networks = linkedMapOf<NetworkKind, NetworkTally>()
    private var congestionSeen = false
    private var lastKbps: Int? = null
    private var lastNetwork: NetworkInput? = null

    /** @param network いま使っている回線。分からなければ null（その間は学ばない）。 */
    fun accept(input: ControlInput, state: QualityState, network: NetworkKind?) {
        noteLevel(input.atMs, state.thermalLevel)
        when (input) {
            is ThermalInput -> acceptThermal(input)
            is NetworkInput -> acceptNetwork(input, state, network)
            is TickInput -> Unit
        }
    }

    /** @param sceneId いちばん長く使った場面。@param effects いちばん長く使った効果。 */
    fun finish(atMs: Long, sceneId: String? = null, effects: EffectSettings = EffectSettings()) = SessionOutcome(
        startedAtEpochMs = startedAtEpochMs,
        durationSec = secondsSinceStart(atMs),
        target = target,
        startBatteryC = startBatteryC,
        maxBatteryC = maxBatteryC,
        charging = charging,
        maxThermalLevel = maxLevel,
        secondsToLevel = secondsToLevel.toMap(),
        batteryCAtSevere = batteryCAtSevere,
        networks = networks.mapNotNull { (kind, tally) -> tally.outcome(kind) },
        sceneId = sceneId,
        effects = effects,
    )

    private fun noteLevel(atMs: Long, level: ThermalLevel) {
        if (level == ThermalLevel.NORMAL || level in secondsToLevel) return
        secondsToLevel[level] = secondsSinceStart(atMs)
        maxLevel = maxOf(maxLevel, level)
    }

    private fun acceptThermal(input: ThermalInput) {
        val battery = input.batteryC?.takeIf { it.isFinite() }
        if (battery != null) {
            startBatteryC = startBatteryC ?: battery
            maxBatteryC = maxOf(maxBatteryC ?: battery, battery)
        }
        // 初めて SEVERE に届いたときの温度だけが、落とし始めの手がかりになる。そのとき測れていなければ、あとの値で埋めない。
        if (!severeSeen && input.status != null && input.status >= ThermalStatus.SEVERE) {
            severeSeen = true
            batteryCAtSevere = battery
        }
    }

    private fun acceptNetwork(input: NetworkInput, state: QualityState, kind: NetworkKind?) {
        val previous = lastNetwork
        lastNetwork = input
        val before = lastKbps
        lastKbps = state.videoBitrateKbps
        // 熱で解像度を落としている間は、送る量が少ないだけで、回線の力は分からない。
        val heatLimited = state.resolution < target.resolution
        if (!heatLimited && before != null && state.videoBitrateKbps < before) congestionSeen = true
        if (previous == null || !input.connected || !previous.connected || kind == null) return

        val tally = networks.getOrPut(kind, ::NetworkTally)
        tally.elapsedMs += (input.atMs - previous.atMs).coerceIn(0, MAX_GAP_MS)
        // 低い値から始めて上げていく途中も、回線の力ではない（学ぶと、低いまま抜け出せなくなる）。
        val probing = !congestionSeen && state.videoBitrateKbps < target.videoBitrateKbps
        val growing = input.queuedMs > previous.queuedMs && input.queuedMs > QUIET_QUEUE_MS
        if (!heatLimited && !probing && !growing) tally.add(input.sentKbps)
    }

    private fun secondsSinceStart(atMs: Long) = (atMs - startedAtMs).coerceAtLeast(0) / 1_000

    /** 送れた量の度数。24時間でも大きさが変わらない。 */
    private class NetworkTally {
        var elapsedMs = 0L
        private val counts = IntArray(MAX_KBPS / BUCKET_KBPS + 1)
        private var total = 0L

        fun add(kbps: Int) {
            counts[kbps.coerceIn(0, MAX_KBPS) / BUCKET_KBPS]++
            total++
        }

        fun outcome(kind: NetworkKind): NetworkOutcome? {
            if (total == 0L) return null
            val rank = (total + 9) / 10
            var seen = 0L
            val bucket = counts.indices.first { i ->
                seen += counts[i]
                seen >= rank
            }
            return NetworkOutcome(kind, elapsedMs / 1_000, bucket * BUCKET_KBPS)
        }
    }

    private companion object {
        const val BUCKET_KBPS = 50
        const val MAX_KBPS = 100_000
        const val MAX_GAP_MS = 5_000L

        /** これ以下の送信待ちの増え方は、キーフレームの大きさによる揺れとみなす。 */
        const val QUIET_QUEUE_MS = 300L
    }
}
