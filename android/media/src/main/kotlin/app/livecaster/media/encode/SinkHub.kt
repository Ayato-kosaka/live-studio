package app.livecaster.media.encode

import android.util.Log
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.encoded.VideoFormat

/**
 * 符号化済みのデータを受け手（送信・録画）へ配る。
 *
 * - 受け手ごとに、形を渡したあと、映像のキーフレームから渡し始める（途中から足しても壊れた絵が出ない）
 * - 映像と音は別のスレッドから来るが、受け手には1つずつ順に渡す
 * - 1つの受け手が例外を投げても、ほかの受け手には届ける（録画の失敗で配信を止めない。OW-015）
 */
internal class SinkHub(
    private val requestKeyFrame: () -> Unit,
    private val onSinkError: (Throwable) -> Unit = { Log.w("SinkHub", "受け手の例外", it) },
) {
    private class Entry(val sink: EncodedFrameSink) {
        var started = false
    }

    private val entries = ArrayList<Entry>()
    private var video: VideoFormat? = null
    private var audio: AudioFormat? = null

    /** 形が変わってから、その形の最初のキーフレームが来るまで。前の形のコマの残りを混ぜない。 */
    private var awaitingKeyAfterFormat = false

    @Synchronized
    fun add(sink: EncodedFrameSink) {
        if (entries.any { it.sink === sink }) return
        entries += Entry(sink)
        if (video != null) requestKeyFrame()
    }

    @Synchronized
    fun remove(sink: EncodedFrameSink) {
        entries.removeAll { it.sink === sink }
    }

    /** 次の [onVideoFormat] まで何も渡さない。符号化を始める・止めるときに呼ぶ。 */
    @Synchronized
    fun reset() {
        video = null
        audio = null
        awaitingKeyAfterFormat = false
        entries.forEach { it.started = false }
    }

    @Synchronized
    fun onVideoFormat(format: VideoFormat) {
        video = format
        awaitingKeyAfterFormat = true
        entries.forEach { if (it.started) guard { it.sink.onVideoFormat(format) } }
    }

    @Synchronized
    fun onAudioFormat(format: AudioFormat) {
        audio = format
        entries.forEach { if (it.started) guard { it.sink.onAudioFormat(format) } }
    }

    @Synchronized
    fun onFrame(frame: EncodedFrame) {
        val v = video ?: return
        val a = audio ?: return
        val isVideo = frame.kind == EncodedFrame.Kind.VIDEO
        if (isVideo && awaitingKeyAfterFormat) {
            if (!frame.isKeyFrame) return
            awaitingKeyAfterFormat = false
        }
        for (entry in entries) {
            if (!entry.started) {
                if (!isVideo || !frame.isKeyFrame) continue
                entry.started = true
                guard {
                    entry.sink.onVideoFormat(v)
                    entry.sink.onAudioFormat(a)
                }
            }
            guard { entry.sink.onFrame(frame) }
        }
    }

    private inline fun guard(block: () -> Unit) {
        try {
            block()
        } catch (e: Exception) {
            onSinkError(e)
        }
    }
}
