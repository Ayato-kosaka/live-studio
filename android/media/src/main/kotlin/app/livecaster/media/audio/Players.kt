package app.livecaster.media.audio

import android.content.Context
import android.net.Uri
import android.util.Log
import java.io.File
import java.io.IOException

/** BGM を裏で復号して溜めておく。音のスレッドは [read] で受け取るだけで、ファイルを待たない。 */
internal class BgmPlayer(
    private val context: Context,
    val track: Uri,
    @Volatile var loop: Boolean,
    private val onFailed: () -> Unit,
) : AutoCloseable {
    // 約1秒。
    private val ring = PcmRing(AudioSpec.SAMPLE_RATE)

    @Volatile
    private var closed = false

    init {
        Thread(::run, "bgm").start()
    }

    private fun run() {
        try {
            var written: Boolean
            do {
                written = false
                var open = true
                AudioDecoder.decode(context, track) { stereo, frames ->
                    written = true
                    ring.write(stereo, frames).also { open = it }
                }
                // 中身の無い曲を繰り返すと、空回りして電池を使い切る。
                if (!written) throw IOException("音が1つも入っていない")
            } while (open && loop)
        } catch (e: IOException) {
            Log.w("BgmPlayer", "曲を流せない", e)
            if (!closed) onFailed()
        }
    }

    fun read(into: FloatArray) {
        ring.read(into)
    }

    override fun close() {
        closed = true
        ring.close()
    }
}

/** 通知の音。短いので全部を読み込んでから鳴らす。 */
internal class AlertSoundPlayer {
    private class Playing(val stereo: FloatArray, val volume: Float) {
        var at = 0
    }

    @Volatile
    private var playing: Playing? = null

    /** 前の音が鳴っていたら、新しい音に替える。 */
    fun play(file: File, volume: Float) {
        Thread({
            try {
                playing = Playing(load(file), volume)
            } catch (e: IOException) {
                Log.w("AlertSoundPlayer", "通知の音を鳴らせない", e)
            }
        }, "alert-sound").start()
    }

    private fun load(file: File): FloatArray {
        val chunks = ArrayList<FloatArray>()
        var frames = 0
        AudioDecoder.decode(file) { stereo, count ->
            chunks += stereo
            frames += count
            frames < MAX_FRAMES
        }
        val all = FloatArray(chunks.sumOf { it.size })
        var at = 0
        for (chunk in chunks) {
            chunk.copyInto(all, at)
            at += chunk.size
        }
        return all
    }

    /** 音のスレッドから呼ぶ。鳴らすものが無ければ無音で埋める。 */
    fun read(into: FloatArray) {
        val p = playing
        val n = if (p == null) 0 else minOf(into.size, p.stereo.size - p.at)
        for (i in 0 until n) into[i] = checkNotNull(p).stereo[p.at + i] * p.volume
        into.fill(0f, n)
        if (p != null) {
            p.at += n
            if (p.at >= p.stereo.size && playing === p) playing = null
        }
    }

    fun stop() {
        playing = null
    }

    private companion object {
        /** 長い曲を選んでもメモリを使い切らないよう、20秒で切る。 */
        const val MAX_FRAMES = AudioSpec.SAMPLE_RATE * 20
    }
}
