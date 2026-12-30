package app.livecaster.media.audio

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTimestamp
import android.media.MediaRecorder
import android.os.SystemClock
import app.livecaster.media.input.MicSource
import java.io.IOException

/** 端末のマイク。USB などの外付けマイクがつながっていれば、OS がそちらを選ぶ。 */
internal class AudioRecordMic(private val context: Context) : MicSource {
    private var record: AudioRecord? = null
    private val timestamp = AudioTimestamp()
    private var framesRead = 0L
    private var blockStartNs = 0L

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
        val opened = try {
            AudioRecord(
                MediaRecorder.AudioSource.CAMCORDER,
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

    override fun read(buffer: ShortArray): Boolean {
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
    }
}
