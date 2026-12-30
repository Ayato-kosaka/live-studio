package app.livecaster.media.device

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import app.livecaster.core.Clock
import app.livecaster.core.control.ThermalInput
import app.livecaster.core.control.ThermalStatus
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.launch
import kotlin.math.abs

/** 電池の状態。機種により取れないものは null。 */
data class BatteryReading(
    val percent: Int? = null,
    val temperatureC: Float? = null,
    /** 放電が負。 */
    val currentMa: Int? = null,
    val charging: Boolean? = null,
)

/**
 * 熱と電池の読み取り（F-11 の入力・F-14 の記録）。判断はせず、`core` の自動制御に渡す形にするだけ。
 */
class DeviceHealth(context: Context, private val clock: Clock) {
    private val context = context.applicationContext
    private val power = context.getSystemService(PowerManager::class.java)
    private val battery = context.getSystemService(BatteryManager::class.java)
    private val headroom = HeadroomReader { seconds ->
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) power.getThermalHeadroom(seconds) else Float.NaN
    }

    /** 10秒ごとと、OS が段の変化を知らせたときに流す。集めるのをやめれば、OS への登録も外れる。 */
    fun thermalInputs(): Flow<ThermalInput> = callbackFlow {
        // 登録した直後に、いまの段が1回届く。
        val listener = PowerManager.OnThermalStatusChangedListener { trySend(readThermal(it)) }
        power.addThermalStatusListener(context.mainExecutor, listener)
        launch {
            while (true) {
                delay(INTERVAL_MS)
                trySend(readThermal(power.currentThermalStatus))
            }
        }
        awaitClose { power.removeThermalStatusListener(listener) }
    }.conflate()

    fun readThermal(): ThermalInput = readThermal(power.currentThermalStatus)

    // 段の知らせ（画面のスレッド）と10秒ごとの読み取りが重なっても、時刻が前後しないように。
    @Synchronized
    private fun readThermal(status: Int): ThermalInput {
        val now = clock.monotonicMs()
        return ThermalInput(
            atMs = now,
            status = toStatus(status),
            headroom = headroom.read(now),
            batteryC = readBattery().temperatureC,
        )
    }

    fun readBattery(): BatteryReading {
        // 受け手を渡さずに登録すると、最後の知らせだけが返る（登録は残らない）。
        val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        val tenths = intent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE) ?: Int.MIN_VALUE
        val charging = when (intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1)) {
            BatteryManager.BATTERY_STATUS_CHARGING, BatteryManager.BATTERY_STATUS_FULL -> true
            BatteryManager.BATTERY_STATUS_DISCHARGING, BatteryManager.BATTERY_STATUS_NOT_CHARGING -> false
            else -> null
        }
        return BatteryReading(
            percent = if (level >= 0 && scale > 0) level * 100 / scale else null,
            temperatureC = if (tenths == Int.MIN_VALUE) null else tenths / 10f,
            currentMa = BatteryCurrent.toMilliamps(
                battery?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW) ?: Int.MIN_VALUE,
                charging,
            ),
            charging = charging,
        )
    }

    private fun toStatus(value: Int): ThermalStatus? = ThermalStatus.entries.getOrNull(value)

    private companion object {
        const val INTERVAL_MS = 10_000L
    }
}

/** 熱の予測の読み取り。続けて読むと OS が NaN を返すので、10秒は前の値を使う。 */
internal class HeadroomReader(private val read: (forecastSeconds: Int) -> Float) {
    private var lastAtMs: Long? = null
    private var last: Float? = null

    fun read(nowMs: Long): Float? {
        if (lastAtMs?.let { nowMs - it < MIN_INTERVAL_MS } == true) return last
        lastAtMs = nowMs
        // 対応していない機種と、読めなかったときは NaN。
        last = read(FORECAST_SEC).takeIf { it.isFinite() && it >= 0f }
        return last
    }

    private companion object {
        const val MIN_INTERVAL_MS = 9_000L
        const val FORECAST_SEC = 10
    }
}

internal object BatteryCurrent {
    /**
     * 決まりはマイクロアンペアで放電が負だが、ミリアンペアで返す機種と、符号が逆の機種がある。
     * 配信中の端末が 10mA も使わないことは無いので、小さすぎる値はミリアンペアとみなす。
     */
    fun toMilliamps(raw: Int, charging: Boolean?): Int? {
        if (raw == Int.MIN_VALUE || raw == 0) return null
        val milliamps = if (abs(raw) < 10_000) raw else raw / 1_000
        return if (charging == false) -abs(milliamps) else milliamps
    }
}
