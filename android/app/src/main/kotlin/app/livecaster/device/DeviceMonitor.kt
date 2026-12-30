package app.livecaster.device

import android.Manifest
import android.app.ActivityManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import app.livecaster.core.control.ThermalStatus
import app.livecaster.core.profile.NetworkKind
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/** 端末のいまの状態。機種により取れない値は null のまま。 */
data class DeviceState(
    val online: Boolean = false,
    val network: NetworkKind? = null,
    val thermal: ThermalStatus? = null,
    val batteryC: Float? = null,
    val batteryPercent: Int? = null,
    val charging: Boolean? = null,
    /** 放電が負。 */
    val batteryCurrentMa: Int? = null,
    /** 通話中（電話・通話アプリ）。鳴っているだけの着信は含まない。 */
    val inCall: Boolean = false,
)

/** アプリが使っている量。 */
data class ProcessLoad(val cpuPercent: Float?, val memoryMb: Int?)

interface DeviceMonitor {
    val state: StateFlow<DeviceState>

    /** 回線が変わった・戻った。 */
    val networkChanges: SharedFlow<Unit>

    fun hasCameraAndMicrophone(): Boolean

    /** 10秒先の熱の予測。取れない機種・取りすぎのときは null。10秒に1回まで。 */
    fun headroom(): Float?

    /** 前に呼んでからの平均。 */
    fun processLoad(): ProcessLoad
}

/** OS から受け取る版。アプリに1つだけ作り、プロセスが終わるまで外さない。 */
class AndroidDeviceMonitor(context: Context) : DeviceMonitor {
    private val app = context.applicationContext
    private val power = app.getSystemService(PowerManager::class.java)
    private val battery = app.getSystemService(BatteryManager::class.java)
    private val audio = app.getSystemService(AudioManager::class.java)
    private val connectivity = app.getSystemService(ConnectivityManager::class.java)
    private val activities = app.getSystemService(ActivityManager::class.java)
    private val main = Handler(Looper.getMainLooper())

    private val current = MutableStateFlow(DeviceState(thermal = power.currentThermalStatus.toThermalStatus()))
    override val state: StateFlow<DeviceState> = current.asStateFlow()

    private val changes = MutableSharedFlow<Unit>(extraBufferCapacity = 1, onBufferOverflow = BufferOverflow.DROP_OLDEST)
    override val networkChanges: SharedFlow<Unit> = changes.asSharedFlow()

    private var lastCpuMs = Process.getElapsedCpuTime()
    private var lastAtMs = SystemClock.elapsedRealtime()

    private val batteryReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = readBattery(intent)
    }

    init {
        ContextCompat.registerReceiver(
            app,
            batteryReceiver,
            IntentFilter(Intent.ACTION_BATTERY_CHANGED),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )?.let(::readBattery)
        orSkip("熱") {
            power.addThermalStatusListener(ContextCompat.getMainExecutor(app)) { status ->
                current.update { it.copy(thermal = status.toThermalStatus()) }
            }
        }
        // 見張れないときは、つながっているものとして始めさせる。回線が無ければ、送信の側で分かる。
        orSkip("回線") { connectivity.registerDefaultNetworkCallback(NetworkWatcher(), main) } ?: current.update { it.copy(online = true) }
        orSkip("通話") { if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) watchAudioMode() else pollAudioMode() }
    }

    /**
     * OS の側の都合で断られることがある（熱の仕組みの無い機種・登録の上限など）。どれも `RuntimeException` で届く。
     * ここで落ちるとアプリを開くことさえできないので、その値だけを諦めて null を返す。
     */
    private inline fun <T> orSkip(what: String, watch: () -> T): T? = try {
        watch()
    } catch (e: RuntimeException) {
        Log.w("DeviceMonitor", "$what を見張れない", e)
        null
    }

    override fun hasCameraAndMicrophone(): Boolean = listOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO)
        .all { ContextCompat.checkSelfPermission(app, it) == PackageManager.PERMISSION_GRANTED }

    override fun headroom(): Float? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        return orSkip("熱の予測") { power.getThermalHeadroom(HEADROOM_FORECAST_SEC) }?.takeUnless { it.isNaN() }
    }

    @Synchronized
    override fun processLoad(): ProcessLoad {
        val cpuMs = Process.getElapsedCpuTime()
        val atMs = SystemClock.elapsedRealtime()
        val elapsed = atMs - lastAtMs
        val percent = if (elapsed > 0) (cpuMs - lastCpuMs) * 100f / elapsed else null
        lastCpuMs = cpuMs
        lastAtMs = atMs
        val memoryKb = orSkip("メモリ") { activities.getProcessMemoryInfo(intArrayOf(Process.myPid())).firstOrNull()?.totalPss }
        return ProcessLoad(percent, memoryKb?.takeIf { it > 0 }?.let { it / 1024 })
    }

    private fun readBattery(intent: Intent) {
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        val tenths = intent.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)
        val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
        val microAmps = orSkip("電流") { battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW) } ?: Int.MIN_VALUE
        current.update {
            it.copy(
                batteryPercent = if (level >= 0 && scale > 0) level * 100 / scale else null,
                // 0 は「測れない」を 0 で返す機種と見分けられないので、使わない。
                batteryC = tenths.takeIf { t -> t != Int.MIN_VALUE && t != 0 }?.let { t -> t / 10f },
                charging = when (status) {
                    BatteryManager.BATTERY_STATUS_CHARGING, BatteryManager.BATTERY_STATUS_FULL -> true
                    BatteryManager.BATTERY_STATUS_DISCHARGING, BatteryManager.BATTERY_STATUS_NOT_CHARGING -> false
                    else -> null
                },
                batteryCurrentMa = microAmps.takeIf { a -> a != Int.MIN_VALUE && a != 0 }?.let { a -> a / 1000 },
            )
        }
    }

    private inner class NetworkWatcher : ConnectivityManager.NetworkCallback() {
        private var network: Network? = null

        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
            val usable = capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
            val kind = when {
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> NetworkKind.WIFI
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> NetworkKind.CELLULAR
                else -> NetworkKind.OTHER
            }
            val before = current.value
            current.update { it.copy(online = usable, network = kind) }
            // 電波の強さが変わるたびに呼ばれるので、相手が変わったときと、使えるようになったときだけ知らせる。
            if (this.network != network || (usable && !before.online)) changes.tryEmit(Unit)
            this.network = network
        }

        override fun onLost(network: Network) {
            this.network = null
            current.update { it.copy(online = false, network = null) }
        }
    }

    @RequiresApi(Build.VERSION_CODES.S)
    private fun watchAudioMode() {
        audio.addOnModeChangedListener(ContextCompat.getMainExecutor(app), ::onAudioMode)
        onAudioMode(audio.mode)
    }

    /** Android 11 までは知らせが無い。 */
    private fun pollAudioMode() {
        orSkip("通話") { onAudioMode(audio.mode) }
        main.postDelayed(::pollAudioMode, MODE_POLL_MS)
    }

    private fun onAudioMode(mode: Int) {
        val inCall = mode == AudioManager.MODE_IN_CALL ||
            mode == AudioManager.MODE_IN_COMMUNICATION ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && mode == AudioManager.MODE_CALL_SCREENING)
        if (current.value.inCall != inCall) current.update { it.copy(inCall = inCall) }
    }

    private companion object {
        const val HEADROOM_FORECAST_SEC = 10
        const val MODE_POLL_MS = 1_000L

        fun Int.toThermalStatus(): ThermalStatus = when (this) {
            PowerManager.THERMAL_STATUS_NONE -> ThermalStatus.NONE
            PowerManager.THERMAL_STATUS_LIGHT -> ThermalStatus.LIGHT
            PowerManager.THERMAL_STATUS_MODERATE -> ThermalStatus.MODERATE
            PowerManager.THERMAL_STATUS_SEVERE -> ThermalStatus.SEVERE
            PowerManager.THERMAL_STATUS_CRITICAL -> ThermalStatus.CRITICAL
            PowerManager.THERMAL_STATUS_EMERGENCY -> ThermalStatus.EMERGENCY
            else -> ThermalStatus.SHUTDOWN
        }
    }
}
