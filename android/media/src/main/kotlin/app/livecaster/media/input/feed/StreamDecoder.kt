package app.livecaster.media.input.feed

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Handler
import android.util.Log
import android.view.Surface
import app.livecaster.core.encoded.EncodedFrame
import java.io.IOException

/** 続けて届く映像・音を、端末の復号器に流し続ける。[handler] のスレッドだけで使う。 */
internal class StreamDecoder(private val handler: Handler, private val listener: Listener) {
    interface Listener {
        fun onFormat(format: MediaFormat) = Unit

        /** [MediaCodec.releaseOutputBuffer] は受けた側が呼ぶ。 */
        fun onOutput(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo)

        /** 復号器が壊れた。もう閉じてある。 */
        fun onBroken()
    }

    private var codec: MediaCodec? = null
    private val waiting = ArrayDeque<EncodedFrame>()
    private val free = ArrayDeque<Int>()

    val isOpen get() = codec != null

    private fun isCurrent(codec: MediaCodec) = codec === this.codec

    /** @return 開けたか。 */
    fun open(format: MediaFormat, surface: Surface?): Boolean {
        close()
        var opening: MediaCodec? = null
        return attempt {
            opening = MediaCodec.createDecoderByType(checkNotNull(format.getString(MediaFormat.KEY_MIME)))
            val decoder = checkNotNull(opening)
            decoder.setCallback(callback, handler)
            decoder.configure(format, surface, null, 0)
            codec = decoder
            decoder.start()
        }.also { if (!it && codec == null) opening?.release() }
    }

    /** @return 入れられたか。false なら、復号が追い付いていないので溜まったものを捨てた。 */
    fun queue(frame: EncodedFrame): Boolean {
        if (waiting.size >= MAX_WAITING) {
            waiting.clear()
            return false
        }
        waiting.addLast(frame)
        feed()
        return true
    }

    private fun feed() {
        val decoder = codec ?: return
        attempt {
            while (waiting.isNotEmpty() && free.isNotEmpty()) {
                val frame = waiting.removeFirst()
                val index = free.removeFirst()
                val buffer = checkNotNull(decoder.getInputBuffer(index))
                if (frame.data.size > buffer.capacity()) {
                    // 決まりから外れた大きさ。壊れた絵を出さないように、入れずに返す。
                    free.addLast(index)
                    continue
                }
                buffer.clear()
                buffer.put(frame.data)
                decoder.queueInputBuffer(index, 0, frame.data.size, frame.ptsUs, 0)
            }
        }
    }

    fun close() {
        val old = codec
        codec = null
        waiting.clear()
        free.clear()
        try {
            old?.release()
        } catch (e: IllegalStateException) {
            Log.w(TAG, "復号器を閉じ損ねた", e)
        }
    }

    /** 復号器の失敗は、どれも閉じて [Listener.onBroken] にする。 */
    private inline fun attempt(block: () -> Unit): Boolean {
        try {
            block()
            return true
        } catch (e: IOException) {
            broken(e)
        } catch (e: IllegalStateException) {
            broken(e)
        } catch (e: IllegalArgumentException) {
            broken(e)
        }
        return false
    }

    private fun broken(e: Exception) {
        Log.w(TAG, "復号できない", e)
        close()
        listener.onBroken()
    }

    private val callback = object : MediaCodec.Callback() {
        override fun onInputBufferAvailable(codec: MediaCodec, index: Int) {
            if (!isCurrent(codec)) return
            free.addLast(index)
            feed()
        }

        override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
            if (isCurrent(codec)) attempt { listener.onOutput(codec, index, info) }
        }

        override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) {
            if (isCurrent(codec)) listener.onFormat(format)
        }

        override fun onError(codec: MediaCodec, e: MediaCodec.CodecException) {
            if (isCurrent(codec)) broken(e)
        }
    }

    private companion object {
        const val TAG = "StreamDecoder"

        /** 2秒ぶん。 */
        const val MAX_WAITING = 120
    }
}
