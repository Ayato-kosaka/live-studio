package app.livecaster.media.audio

import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import app.livecaster.media.MicDevice
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.distinctUntilChanged

/** つながっているマイクの一覧と、覚えておいた名前からの引き当て（F-29）。 */
internal class MicDevices(context: Context) {
    val manager: AudioManager = context.getSystemService(AudioManager::class.java)

    /** 見る人がいるあいだだけ、抜き差しの知らせを受け取る。 */
    val all: Flow<List<MicDevice>> = callbackFlow {
        val callback = onChanged { trySend(read()) }
        // 登録した直後に、いまの一覧が届く。
        manager.registerAudioDeviceCallback(callback, Handler(Looper.getMainLooper()))
        awaitClose { manager.unregisterAudioDeviceCallback(callback) }
    }.conflate().distinctUntilChanged()

    private fun read(): List<MicDevice> = connected().map { describe(it) }.distinctBy { it.key }.sortedBy { it.kind }

    fun find(key: String): AudioDeviceInfo? = connected().firstOrNull { describe(it).key == key }

    private fun connected() = manager.getDevices(AudioManager.GET_DEVICES_INPUTS).filter { kindOf(it.type) != null }

    private fun describe(device: AudioDeviceInfo): MicDevice {
        val kind = checkNotNull(kindOf(device.type))
        // 端末のマイクは、向きの違うものが何本か並ぶ。どれを使うかは OS に任せ、1つとして見せる。
        // 番号（id）は差し直すたびに変わるので使わない。
        val name = if (kind == MicDevice.Kind.BUILT_IN) "" else device.productName?.toString().orEmpty()
        return MicDevice("$kind:$name", kind, name)
    }

    companion object {
        fun kindOf(type: Int): MicDevice.Kind? = when (type) {
            AudioDeviceInfo.TYPE_BUILTIN_MIC -> MicDevice.Kind.BUILT_IN
            AudioDeviceInfo.TYPE_WIRED_HEADSET -> MicDevice.Kind.WIRED
            AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_HEADSET -> MicDevice.Kind.USB
            // 通話用の音の道を開く決まった口（setCommunicationDevice）が、Android 12 からしか無い。
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO, AudioDeviceInfo.TYPE_BLE_HEADSET ->
                MicDevice.Kind.BLUETOOTH.takeIf { Build.VERSION.SDK_INT >= Build.VERSION_CODES.S }
            else -> null
        }

        fun onChanged(block: () -> Unit) = object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) = block()

            override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) = block()
        }
    }
}
