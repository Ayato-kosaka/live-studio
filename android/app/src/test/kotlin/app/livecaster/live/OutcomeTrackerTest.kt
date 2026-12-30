package app.livecaster.live

import app.livecaster.core.control.BeautyCap
import app.livecaster.core.control.NetworkInput
import app.livecaster.core.control.PreviewMode
import app.livecaster.core.control.QualityState
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.control.ThermalStatus
import app.livecaster.core.profile.NetworkKind
import app.livecaster.core.scene.EffectSettings
import app.livecaster.device.DeviceState
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class OutcomeTrackerTest {
    private val target = QualityTarget(Resolution.P1080, 30, 6_000)
    private val device = DeviceState(network = NetworkKind.CELLULAR, batteryC = 33f, charging = false)
    private val tracker = OutcomeTracker(startedAtEpochMs = 5, startedAtMs = 0, target = target, start = device)

    private fun second(at: Int, kbps: Int, queuedMs: Long = 0, connected: Boolean = true, level: ThermalLevel = ThermalLevel.NORMAL, state: DeviceState = device) =
        tracker.add(
            NetworkInput(atMs = at * 1_000L, connected = connected, queuedMs = queuedMs, queuedBytes = 0, sentKbps = kbps),
            QualityState(level, Resolution.P1080, 30, 6_000, widgetFps = 10, beauty = BeautyCap.FULL, preview = PreviewMode.FULL),
            state,
        )

    private fun outcome() = tracker.outcome(60_000, "scene", EffectSettings())

    @Test
    fun lowTenPercentIsTheRateTheNetworkAlmostAlwaysReached() {
        repeat(90) { second(it, 6_000) }
        repeat(10) { second(90 + it, 2_000) }
        assertEquals(2_000, outcome().networks.single().sustainedKbps)
        assertEquals(100, outcome().networks.single().seconds)
    }

    @Test
    fun ratesWhileTheQueueGrowsAreNotCounted() {
        repeat(20) { second(it, 5_000) }
        repeat(10) { second(20 + it, 800, queuedMs = 1_500L + it * 500) }
        assertEquals(5_000, outcome().networks.single().sustainedKbps)
    }

    @Test
    fun timeWithoutAConnectionIsNotAnOutcome() {
        repeat(10) { second(it, 0, connected = false) }
        assertTrue(outcome().networks.isEmpty())
    }

    @Test
    fun remembersHowLongItTookToGetHot() {
        second(1, 6_000)
        second(300, 6_000, level = ThermalLevel.WARM, state = device.copy(batteryC = 38f))
        second(400, 6_000, level = ThermalLevel.HOT, state = device.copy(batteryC = 43f, thermal = ThermalStatus.SEVERE))
        second(500, 6_000, level = ThermalLevel.WARM, state = device.copy(batteryC = 40f, thermal = ThermalStatus.MODERATE))
        val outcome = outcome()
        assertEquals(mapOf(ThermalLevel.WARM to 300L, ThermalLevel.HOT to 400L), outcome.secondsToLevel)
        assertEquals(ThermalLevel.HOT, outcome.maxThermalLevel)
        assertEquals(43f, outcome.batteryCAtSevere)
        assertEquals(43f, outcome.maxBatteryC)
        assertEquals(33f, outcome.startBatteryC)
    }
}
