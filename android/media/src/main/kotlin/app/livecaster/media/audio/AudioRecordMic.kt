package app.livecaster.media.audio

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTimestamp
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import app.livecaster.media.MicDevice
import app.livecaster.media.input.MicSource
import java.io.IOException

/**
 * マイク。選んでいなければ OS に任せる（USB などの外付けマイクがつながっていれば、OS がそちらを選ぶ）。
 * 選んだマイクを抜いたら端末のマイクで続け、差し直したら戻る。
 */
internal class AudioRecordMic(private val context: Context, private val devices: MicDevices) : MicSource {
    private var record: AudioRecord? = null

    private var selected: String? = null

    /** いま開いているもの。選んだものを開いていなければ null。 */
    private var openedKey: String? = null

    /** 選び直した・抜き差しがあった。次に読む前に、開くものを見直す。 */
    @Volatile
    private var stale = false
    private val callback = MicDevices.onChanged { stale = true }
    private var watching = false
    private var communicating = false
    private val timestamp = AudioTimestamp()
    private var framesRead = 0L
    private var blockStartNs = 0L

    override fun select(key: String?) {
        if (key == selected) return
        selected = key
        stale = true
    }

    /** 抜き差しは、選んでいるあいだだけ気にする。 */
    private fun watch(on: Boolean) {
        if (on == watching) return
        watching = on
        if (on) {
            devices.manager.registerAudioDeviceCallback(callback, Handler(Looper.getMainLooper()))
        } else {
            devices.manager.unregisterAudioDeviceCallback(callback)
        }
    }

    // 許可は直前に確かめている。
    @SuppressLint("MissingPermission")
    override fun open() {
        close()
        if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            throw IOException("マイクの許可が無い")
        }
        val min = AudioRecord.getMinBufferSize(
            AudioSpec.SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (min <= 0) throw IOException("48kHz で録れない")
        // 約340ミリ秒ぶん。混ぜるスレッドが一瞬止まっても、音が抜けないように。
        val bytes = maxOf(min * 2, AudioSpec.BLOCK * 2 * 16)
        stale = false
        val key = selected
        watch(key != null)
        val device = key?.let(devices::find)
        val wireless = device != null && MicDevices.kindOf(device.type) == MicDevice.Kind.BLUETOOTH
        useWireless(if (wireless) device else null)
        val opened = try {
            AudioRecord(
                // CAMCORDER はカメラの向きの端末のマイクを選ぶ決まりなので、無線のマイクを頼むときは使わない。
                if (wireless) MediaRecorder.AudioSource.MIC else MediaRecorder.AudioSource.CAMCORDER,
                AudioSpec.SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                bytes,
            )
        } catch (e: IllegalArgumentException) {
            throw IOException("マイクを開けない", e)
        }
        if (opened.state != AudioRecord.STATE_INITIALIZED) {
            opened.release()
            throw IOException("マイクを用意できない")
        }
        if (device != null && !opened.setPreferredDevice(device)) Log.w(TAG, "選んだマイクを使えない")
        openedKey = key.takeIf { device != null }
        try {
            opened.startRecording()
        } catch (e: IllegalStateException) {
            opened.release()
            throw IOException("マイクを始められない", e)
        }
        if (opened.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
            opened.release()
            throw IOException("マイクが使われている")
        }
        framesRead = 0
        record = opened
    }

    /** 無線のマイクは、通話用の音の道を開いてからでないと録れない。使い終えたら必ず閉じる（ほかのアプリの音が悪いままになる）。 */
    private fun useWireless(device: AudioDeviceInfo?) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        val manager = devices.manager
        if (device != null) {
            val path = manager.availableCommunicationDevices.firstOrNull { it.type == device.type }
            communicating = path != null && manager.setCommunicationDevice(path)
            if (!communicating) Log.w(TAG, "無線のマイクの道を開けない")
        } else if (communicating) {
            communicating = false
            manager.clearCommunicationDevice()
        }
    }

    /** 開き直す必要があるか。 */
    private fun shouldReopen(): Boolean {
        if (!stale) return false
        stale = false
        return selected?.takeIf { devices.find(it) != null } != openedKey
    }

    override fun read(buffer: ShortArray): Boolean {
        if (record != null && shouldReopen()) {
            try {
                open()
            } catch (e: IOException) {
                Log.w(TAG, "マイクを替えられない", e)
                return false
            }
        }
        val r = record ?: return false
        var filled = 0
        while (filled < buffer.size) {
            val n = r.read(buffer, filled, buffer.size - filled, AudioRecord.READ_BLOCKING)
            if (n <= 0) return false
            filled += n
        }
        val start = framesRead
        framesRead += buffer.size
        blockStartNs = if (r.getTimestamp(timestamp, AudioTimestamp.TIMEBASE_BOOTTIME) == AudioRecord.SUCCESS) {
            timestamp.nanoTime + (start - timestamp.framePosition) * 1_000_000_000L / AudioSpec.SAMPLE_RATE
        } else {
            SystemClock.elapsedRealtimeNanos() - buffer.size * 1_000_000_000L / AudioSpec.SAMPLE_RATE
        }
        return true
    }

    override fun lastBlockStartNs(): Long = blockStartNs

    override fun close() {
        record?.let {
            try {
                it.stop()
            } catch (_: IllegalStateException) {
                // 始まる前に閉じた。
            }
            it.release()
        }
        record = null
        openedKey = null
        watch(false)
        useWireless(null)
    }

    private companion object {
        const val TAG = "AudioRecordMic"
    }
}
