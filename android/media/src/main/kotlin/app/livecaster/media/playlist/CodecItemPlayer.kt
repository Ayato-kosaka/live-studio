package app.livecaster.media.playlist

import android.graphics.BitmapFactory
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.util.Log
import android.view.Surface
import app.livecaster.media.audio.AudioDecoder
import app.livecaster.media.audio.PcmRing
import app.livecaster.media.gl.SourceShape
import java.io.File
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

/** 端末の復号器で流す。 */
internal object CodecItemPlayer : ItemPlayer {
    private const val TAG = "CodecItemPlayer"
    private const val TIMEOUT_US = 5_000L

    /** これより遅れたコマは、出さずに捨てて追い付く。 */
    private const val LATE_NS = 100_000_000L

    override fun kindOf(file: File): MediaKind? {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.path)
            val types = (0 until extractor.trackCount).map { extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME).orEmpty() }
            if (types.any { it.startsWith("video/") }) return MediaKind.VIDEO
            if (types.any { it.startsWith("audio/") }) return MediaKind.SOUND
        } catch (_: IOException) {
            // 画像は、ここでは読めないことが多い。下で確かめる。
        } catch (e: RuntimeException) {
            Log.w(TAG, "素材の中身が分からない: ${e.javaClass.simpleName}")
        } finally {
            extractor.release()
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        return MediaKind.STILL.takeIf { bounds.outWidth > 0 }
    }

    override fun play(
        file: File,
        kind: MediaKind,
        fromMs: Long,
        surface: Surface?,
        ring: PcmRing,
        events: ItemPlayer.Events,
        stop: () -> Boolean,
    ): Long? = if (kind == MediaKind.VIDEO) {
        playVideo(file, fromMs, checkNotNull(surface), ring, events, stop)
    } else {
        playSound(file, fromMs, ring, stop)
    }

    /** 溜める量は待ち行列の長さで決まるので、書けた分がそのまま、聞こえている位置の目安になる。 */
    private fun playSound(file: File, fromMs: Long, ring: PcmRing, stop: () -> Boolean): Long? {
        var frames = 0L
        var stopped = false
        AudioDecoder.decode(file, fromMs) { stereo, count ->
            val open = ring.write(stereo, count)
            frames += count
            stopped = !open || stop()
            !stopped
        }
        return if (stopped) fromMs + frames / 48 else null
    }

    private fun playVideo(file: File, fromMs: Long, surface: Surface, ring: PcmRing, events: ItemPlayer.Events, stop: () -> Boolean): Long? {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        val started = CountDownLatch(1)
        val ended = AtomicBoolean()
        val sound = thread(name = "playlist-sound") {
            // 絵が出るのを待ってから鳴らす。開くのに時間のかかる動画で、音だけ先に進まないように。
            started.await()
            if (ended.get()) return@thread
            try {
                AudioDecoder.decode(file, fromMs) { stereo, count -> ring.write(stereo, count) && !ended.get() && !stop() }
            } catch (e: IOException) {
                // 音の無い動画。絵だけを流す。
                Log.i(TAG, "動画の音は無い: ${e.message}")
            }
        }
        try {
            extractor.setDataSource(file.path)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true
            } ?: throw IOException("映像が入っていない")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val decoder = MediaCodec.createDecoderByType(checkNotNull(format.getString(MediaFormat.KEY_MIME)))
            codec = decoder
            decoder.configure(format, surface, null, 0)
            decoder.start()
            if (fromMs > 0) extractor.seekTo(fromMs * 1_000, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val position = pump(extractor, decoder, fromMs * 1_000, stop) {
                // 前の絵を出しているうちに形だけ替えると、前の絵がゆがむ。
                events.onShape(shapeOf(format))
                events.onShown()
                started.countDown()
            }
            if (position == null) sound.join(TimeUnit.SECONDS.toMillis(1))
            return position
        } catch (e: IllegalStateException) {
            throw IOException("動画を復号できない", e)
        } catch (e: IllegalArgumentException) {
            throw IOException("対応していない動画", e)
        } catch (e: RuntimeException) {
            throw IOException("動画を読めない", e)
        } finally {
            ended.set(true)
            started.countDown()
            codec?.release()
            extractor.release()
        }
    }

    /** 回転の印がある動画は、復号器が立てて渡す。 */
    private fun shapeOf(format: MediaFormat): SourceShape {
        val width = format.getInteger(MediaFormat.KEY_WIDTH)
        val height = format.getInteger(MediaFormat.KEY_HEIGHT)
        val turned = format.getInteger(MediaFormat.KEY_ROTATION, 0) % 180 != 0
        return SourceShape(if (turned) height else width, if (turned) width else height, followsDevice = false)
    }

    private fun pump(extractor: MediaExtractor, decoder: MediaCodec, fromUs: Long, stop: () -> Boolean, onFirst: () -> Unit): Long? {
        val info = MediaCodec.BufferInfo()
        var startNs = 0L
        var inputDone = false
        var positionUs = fromUs
        while (true) {
            if (stop()) return positionUs / 1_000
            if (!inputDone) {
                val index = decoder.dequeueInputBuffer(TIMEOUT_US)
                if (index >= 0) {
                    val size = extractor.readSampleData(checkNotNull(decoder.getInputBuffer(index)), 0)
                    if (size < 0) {
                        decoder.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputDone = true
                    } else {
                        decoder.queueInputBuffer(index, 0, size, extractor.sampleTime, 0)
                        extractor.advance()
                    }
                }
            }
            val index = decoder.dequeueOutputBuffer(info, TIMEOUT_US)
            if (index < 0) continue
            // 続きから流すときは、手前のキーフレームから復号し、頼まれた所までは出さない。
            val visible = info.size > 0 && info.presentationTimeUs >= fromUs
            if (!visible) {
                decoder.releaseOutputBuffer(index, false)
            } else {
                if (startNs == 0L) startNs = System.nanoTime() - (info.presentationTimeUs - fromUs) * 1_000
                val first = positionUs == fromUs
                positionUs = info.presentationTimeUs + 1
                val showAtNs = startNs + (info.presentationTimeUs - fromUs) * 1_000
                // 時刻の大きく飛んだ動画でも、止める頼みを聞き逃さない。
                while (true) {
                    val waitMs = (showAtNs - System.nanoTime()) / 1_000_000
                    if (waitMs <= 0) break
                    if (stop()) return positionUs / 1_000
                    Thread.sleep(minOf(waitMs, 100))
                }
                val late = System.nanoTime() - showAtNs > LATE_NS
                if (first) onFirst()
                if (late && !first) decoder.releaseOutputBuffer(index, false) else decoder.releaseOutputBuffer(index, showAtNs)
            }
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return null
        }
    }
}
