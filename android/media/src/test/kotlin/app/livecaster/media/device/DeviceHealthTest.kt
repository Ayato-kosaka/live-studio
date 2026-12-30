package app.livecaster.media.device

import android.content.Context
import android.content.Intent
import android.os.BatteryManager
import android.os.PowerManager
import androidx.test.core.app.ApplicationProvider
import app.livecaster.core.Clock
import app.livecaster.core.control.ThermalStatus
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import kotlin.test.assertEquals
import kotlin.test.assertNull

@RunWith(RobolectricTestRunner::class)
class DeviceHealthTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val clock = object : Clock {
        override fun monotonicMs() = 12_345L

        override fun epochMs() = 0L
    }

    @Test
    fun 電池と熱の段を制御の入力の形で読む() {
        @Suppress("DEPRECATION") // 試験で電池の知らせを置くには、これしか無い。
        context.sendStickyBroadcast(
            Intent(Intent.ACTION_BATTERY_CHANGED)
                .putExtra(BatteryManager.EXTRA_LEVEL, 45)
                .putExtra(BatteryManager.EXTRA_SCALE, 50)
                .putExtra(BatteryManager.EXTRA_TEMPERATURE, 413)
                .putExtra(BatteryManager.EXTRA_STATUS, BatteryManager.BATTERY_STATUS_DISCHARGING),
        )
        shadowOf(context.getSystemService(PowerManager::class.java))
            .setCurrentThermalStatus(PowerManager.THERMAL_STATUS_SEVERE)
        val health = DeviceHealth(context, clock)
        val battery = health.readBattery()
        assertEquals(90, battery.percent)
        assertEquals(false, battery.charging)
        val input = health.readThermal()
        assertEquals(12_345, input.atMs)
        assertEquals(ThermalStatus.SEVERE, input.status)
        assertEquals(41.3f, input.batteryC)
    }

    @Test
    fun 熱の予測は続けて読まず値が無ければnullにする() {
        var reads = 0
        var value = 0.7f
        val reader = HeadroomReader { reads++; value }
        assertEquals(0.7f, reader.read(0))
        assertEquals(0.7f, reader.read(1_000))
        assertEquals(1, reads)
        value = Float.NaN
        assertNull(reader.read(10_000))
        assertEquals(2, reads)
    }

    @Test
    fun 電流は機種による単位と符号の違いをそろえる() {
        assertEquals(-850, BatteryCurrent.toMilliamps(-850_000, charging = false))
        assertEquals(-850, BatteryCurrent.toMilliamps(850_000, charging = false))
        assertEquals(-850, BatteryCurrent.toMilliamps(-850, charging = false))
        assertEquals(1_200, BatteryCurrent.toMilliamps(1_200_000, charging = true))
        // 給電しながらでも、足りなければ電池は減る。
        assertEquals(-300, BatteryCurrent.toMilliamps(-300_000, charging = true))
        assertNull(BatteryCurrent.toMilliamps(Int.MIN_VALUE, charging = false))
        assertNull(BatteryCurrent.toMilliamps(0, charging = false))
    }
}
