package app.livecaster.media.record

import android.os.StatFs
import android.util.Log
import app.livecaster.core.Clock
import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrameSink
import app.livecaster.core.encoded.VideoFormat
import app.livecaster.media.RecordingConfig
import app.livecaster.media.RecordingFailure
import app.livecaster.media.RecordingState
import java.io.File
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * 録画（F-12）。配信用に符号化したデータを受け取り、専用のスレッドでファイルに書く。
 *
 * 受け取る側は待たない。書き込みが遅れて [MAX_QUEUED_BYTES] を超えたら、録画の映像だけを次のキーフレームまで飛ばす。
 * 録画がどう失敗しても、配信には何も起きない（OW-015）。
 */
internal class Recorder(
    private val config: RecordingConfig,
    private val clock: Clock,
    private val freeBytes: () -> Long = { availableBytes(config.directory) },
    private val writers: PartWriter.Factory = PartWriter.Factory(::Mp4PartWriter),
    private val onState: (RecordingState) -> Unit,
) : EncodedFrameSink {
    private sealed interface Item {
        class Video(val format: VideoFormat) : Item

        class Audio(val format: AudioFormat) : Item

        class Frame(val frame: EncodedFrame) : Item

        data object End : Item
    }

    private val lock = ReentrantLock()
    private val arrived = lock.newCondition()
    private val queue = ArrayDeque<Item>()
    private var queuedBytes = 0L
    private var ended = false

    /** 溢れたので、次のキーフレームまで受け取らない。 */
    private var skipping = false

    // ここから下は録画のスレッドだけで触る。
    private val files = ArrayList<File>()
    private val startedAtMs = clock.monotonicMs()
    private val name = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date(clock.epochMs()))
    private var video: VideoFormat? = null
    private var audio: AudioFormat? = null
    private var part: Part? = null
    private var partNumber = 0
    private var bytes = 0L
    private var lastReportMs = Long.MIN_VALUE

    private class Part(val file: File, val temporary: File, val writer: PartWriter, val basePtsUs: Long)

    private class NoSpaceException : IOException("空き容量が足りない")

    private val thread = Thread(::run, "recorder").apply { start() }

    override fun onVideoFormat(format: VideoFormat) = offer(Item.Video(format), 0)

    override fun onAudioFormat(format: AudioFormat) = offer(Item.Audio(format), 0)

    override fun onFrame(frame: EncodedFrame) {
        lock.withLock {
            if (skipping) {
                val canResume = frame.kind == EncodedFrame.Kind.VIDEO && frame.isKeyFrame
                if (!canResume || queuedBytes > MAX_QUEUED_BYTES / 2) return
                skipping = false
            }
            if (queuedBytes + frame.data.size > MAX_QUEUED_BYTES) {
                skipping = true
                return
            }
        }
        offer(Item.Frame(frame), frame.data.size)
    }

    private fun offer(item: Item, size: Int): Unit = lock.withLock {
        if (ended) return
        queue.addLast(item)
        queuedBytes += size
        arrived.signalAll()
    }

    /** 残りを書き終えて閉じる。待たない。終わったら [RecordingState.Finished] が出る。 */
    fun stop() {
        lock.withLock {
            if (ended) return
            queue.addLast(Item.End)
            ended = true
            arrived.signalAll()
        }
    }

    /** 閉じ終わるまで待つ。 */
    fun join() = thread.join()

    private fun take(): Item = lock.withLock {
        while (queue.isEmpty()) arrived.await()
        val item = queue.removeFirst()
        if (item is Item.Frame) queuedBytes -= item.frame.data.size
        item
    }

    private fun run() {
        var failure: RecordingFailure? = null
        try {
            prepare()
            report(force = true)
            while (true) {
                when (val item = take()) {
                    is Item.Video -> {
                        // MP4 の1本の中で大きさは変えられない。次のキーフレームから新しい1本にする。
                        closePart()
                        video = item.format
                    }
                    is Item.Audio -> {
                        closePart()
                        audio = item.format
                    }
                    is Item.Frame -> write(item.frame)
                    Item.End -> break
                }
            }
            closePart()
        } catch (e: NoSpaceException) {
            Log.w(TAG, "空き容量が足りないので録画を終える")
            failure = RecordingFailure.NO_SPACE
        } catch (e: IOException) {
            Log.e(TAG, "録画に書けない", e)
            failure = if (freeBytes() < SAFETY_BYTES) RecordingFailure.NO_SPACE else RecordingFailure.WRITE_ERROR
        } catch (e: RuntimeException) {
            // 機種ごとの MP4 の書き手が、約束に無い例外を投げることがある。このスレッドで落ちると配信ごと終わる。
            Log.e(TAG, "録画の失敗", e)
            failure = RecordingFailure.WRITE_ERROR
        } finally {
            if (failure != null) closeAfterFailure()
            lock.withLock {
                ended = true
                queue.clear()
                queuedBytes = 0
            }
            onState(RecordingState.Finished(files.toList(), failure))
        }
    }

    private fun prepare() {
        val directory = config.directory
        if (!directory.isDirectory && !directory.mkdirs()) throw IOException("録画の置き場を作れない")
        // 前回、書いている途中で落ちた残り。再生できないので場所を空ける。
        directory.listFiles { file -> file.name.endsWith(TEMPORARY) }?.forEach { it.delete() }
        checkSpace()
    }

    private fun checkSpace() {
        if (freeBytes() < config.minFreeBytes) throw NoSpaceException()
    }

    private fun write(frame: EncodedFrame) {
        val isKey = frame.kind == EncodedFrame.Kind.VIDEO && frame.isKeyFrame
        val current = part
        if (isKey && (current == null || frame.ptsUs - current.basePtsUs >= config.splitEveryMs * 1_000)) {
            closePart()
            openPart(frame.ptsUs)
        }
        // 映像のキーフレームが来るまでの音は、始まりの絵が無いので入れない。
        val open = part ?: return
        val pts = frame.ptsUs - open.basePtsUs
        if (pts < 0) return
        open.writer.write(frame, pts)
        bytes += frame.data.size
        report(force = false)
    }

    private fun openPart(basePtsUs: Long) {
        checkSpace()
        partNumber++
        val file = File(config.directory, "live-$name-%02d.mp4".format(Locale.US, partNumber))
        val temporary = File(file.path + TEMPORARY)
        val writer = writers.open(temporary, checkNotNull(video), checkNotNull(audio))
        part = Part(file, temporary, writer, basePtsUs)
    }

    /** 再生できる形に閉じてから、正しい名前に変える。途中で落ちたものと見分けるため。 */
    private fun closePart() {
        val closing = part ?: return
        part = null
        try {
            closing.writer.finish()
        } catch (e: IOException) {
            closing.temporary.delete()
            throw e
        }
        if (!closing.temporary.renameTo(closing.file)) throw IOException("録画の名前を変えられない")
        files += closing.file
    }

    private fun closeAfterFailure() {
        try {
            closePart()
        } catch (e: IOException) {
            Log.w(TAG, "書きかけの録画を残せない", e)
        } catch (e: RuntimeException) {
            Log.w(TAG, "書きかけの録画を残せない", e)
        }
    }

    /** 1秒ごとに、空きを確かめて状態を知らせる。 */
    private fun report(force: Boolean) {
        val now = clock.monotonicMs()
        if (!force && now - lastReportMs < 1_000) return
        lastReportMs = now
        checkSpace()
        val kbps = (video?.bitrateKbps ?: 0) + (audio?.bitrateKbps ?: 0)
        val left = (freeBytes() - config.minFreeBytes).coerceAtLeast(0)
        val remaining = if (kbps == 0) Long.MAX_VALUE else left * 8 / (kbps * 1_000L)
        onState(RecordingState.On(startedAtMs, bytes, maxOf(1, partNumber), remaining, part?.file?.name))
    }

    companion object {
        private const val TAG = "Recorder"
        private const val TEMPORARY = ".part"

        /** 6Mbps で約20秒ぶん。 */
        const val MAX_QUEUED_BYTES = 16L * 1024 * 1024
        private const val SAFETY_BYTES = 50L * 1024 * 1024

        private fun availableBytes(directory: File): Long = try {
            StatFs(directory.path).availableBytes
        } catch (e: IllegalArgumentException) {
            // 置き場ごと無くなった（取り外せる記憶媒体など）。
            Log.w(TAG, "空き容量を読めない", e)
            0
        }
    }
}
