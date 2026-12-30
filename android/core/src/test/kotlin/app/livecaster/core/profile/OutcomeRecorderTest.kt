package app.livecaster.core.profile

import app.livecaster.core.control.ControlInput
import app.livecaster.core.control.DefaultQualityController
import app.livecaster.core.control.NetworkInput
import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.ThermalInput
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.control.ThermalStatus
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class OutcomeRecorderTest {
    private val start = 5_000L

    private class Session(config: QualityConfig, start: Long) {
        val controller = DefaultQualityController(config)
        val recorder = OutcomeRecorder(start, 1_798_452_000_000, config.target)

        fun feed(input: ControlInput, kind: NetworkKind? = NetworkKind.CELLULAR) =
            recorder.accept(input, controller.accept(input), kind)
    }

    private fun network(second: Int, sent: Int, queued: Long = 50, connected: Boolean = true) =
        NetworkInput(start + second * 1_000L, connected, queued, 0, sent)

    @Test
    fun 段に届いた時刻と_SEVEREのときの温度を残す() {
        val s = Session(QualityConfig(), start)
        s.feed(ThermalInput(start, ThermalStatus.NONE, batteryC = 34f))
        s.feed(ThermalInput(start + 60_000, ThermalStatus.NONE, batteryC = 39f))
        s.feed(ThermalInput(start + 120_000, ThermalStatus.SEVERE, batteryC = 40.5f))
        s.feed(ThermalInput(start + 180_000, ThermalStatus.SEVERE, batteryC = 43f))
        val outcome = s.recorder.finish(start + 600_000, sceneId = "walk")
        assertEquals(mapOf(ThermalLevel.WARM to 60L, ThermalLevel.HOT to 120L), outcome.secondsToLevel)
        assertEquals(ThermalLevel.HOT, outcome.maxThermalLevel)
        assertEquals(40.5f, outcome.batteryCAtSevere)
        assertEquals(34f to 43f, outcome.startBatteryC to outcome.maxBatteryC)
        assertEquals(600, outcome.durationSec)
        assertEquals("walk", outcome.sceneId)
    }

    @Test
    fun 送れた量の低い方から10パーセントを_回線ごとに残す() {
        val s = Session(QualityConfig(), start)
        for (t in 0..1_000) s.feed(network(t, if (t % 20 == 0) 4_000 else 6_100))
        for (t in 1_001..1_300) s.feed(network(t, 6_100), NetworkKind.WIFI)
        val networks = s.recorder.finish(start + 1_300_000).networks.associateBy { it.kind }
        assertEquals(NetworkOutcome(NetworkKind.CELLULAR, 1_000, 6_100), networks[NetworkKind.CELLULAR])
        assertEquals(300, networks.getValue(NetworkKind.WIFI).seconds)
    }

    @Test
    fun 詰まる回線では_実際に送れた量が残る() {
        val s = Session(QualityConfig(), start)
        for (t in 0..60) s.feed(network(t, 2_000, queued = 1_000L + t * 10))
        for (t in 61..600) s.feed(network(t, 1_900))
        val outcome = s.recorder.finish(start + 600_000).networks.single()
        assertTrue(outcome.sustainedKbps in 1_800..2_000, "$outcome")
    }

    /** 低く始めた回の、上げていく途中を学ぶと、次もまた低く始まって抜け出せなくなる。 */
    @Test
    fun 低く始めて上げていく途中は_回線の限界とみなさない() {
        val config = QualityConfig(target = QualityTarget(), startBitrateKbps = 2_000)
        val s = Session(config, start)
        for (t in 0..100) s.feed(network(t, 2_100))
        assertEquals(emptyList(), s.recorder.finish(start + 100_000).networks)
    }

    @Test
    fun 熱で画質を落としている間は_回線の実績に入れない() {
        val s = Session(QualityConfig(), start)
        s.feed(ThermalInput(start, ThermalStatus.CRITICAL))
        for (t in 0..600) s.feed(network(t, 1_600))
        assertEquals(emptyList(), s.recorder.finish(start + 600_000).networks)
    }

    @Test
    fun 切れている間と_回線の種類が分からない間は数えない() {
        val s = Session(QualityConfig(), start)
        for (t in 0..300) s.feed(network(t, 0, connected = false))
        for (t in 301..600) s.feed(network(t, 6_000), kind = null)
        assertEquals(emptyList(), s.recorder.finish(start + 600_000).networks)
    }

    /** 記録 → 学ぶ → 提案、の一続き。 */
    @Test
    fun 遅い回線の配信を3回学ぶと_次は低く始まる() {
        val personalizer = DefaultPersonalizer()
        var profile = StreamProfile()
        repeat(3) { n ->
            val config = personalizer.suggest(profile, StartContext(NetworkKind.CELLULAR)).config
            if (n < 1) assertEquals(6_000, config.startBitrateKbps)
            val s = Session(config, start)
            for (t in 0..30) s.feed(network(t, 2_500, queued = 1_000L + t * 10))
            for (t in 31..1_800) s.feed(network(t, 2_400))
            val outcome = s.recorder.finish(start + 1_800_000).copy(startedAtEpochMs = n.toLong())
            profile = personalizer.learn(profile, outcome)
        }
        val next = personalizer.suggest(profile, StartContext(NetworkKind.CELLULAR))
        assertTrue(next.config.startBitrateKbps in 1_500..2_500, "$next")
        assertEquals(6_000, personalizer.suggest(profile, StartContext(NetworkKind.WIFI)).config.startBitrateKbps)
    }
}
