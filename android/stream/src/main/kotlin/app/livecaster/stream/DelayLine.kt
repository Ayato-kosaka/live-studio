package app.livecaster.stream

import app.livecaster.core.encoded.AudioFormat
import app.livecaster.core.encoded.EncodedFrame
import app.livecaster.core.encoded.EncodedFrame.Kind
import app.livecaster.core.encoded.VideoFormat

/** 溜めてあるフレームと、それを符号化したときの形。 */
internal class DelayedFrame(val frame: EncodedFrame, val video: VideoFormat?, val audio: AudioFormat?)

/**
 * 符号化済みのデータを [delayMs] だけ溜めて、撮った速さで出す。時刻の計算だけで、送ることは知らない。
 *
 * - 時刻は、溜め始めを 0 とする1本の軸に置き直す。映像を作り直して元の時刻が 0 に戻っても、止まっていた長さを空けて続きになる
 * - 出せないあいだ（回線が切れているなど）は進めない。出せるようになったら、溜めた分の続きから出し、
 *   決めた遅れに追いつくまで [CATCH_UP] の速さで進める
 * - [maxBytes] を超えたら、古いほうからキーフレームの単位で捨てる（途中だけ抜くと絵が崩れるため）
 *
 * 呼ぶ側が1つずつ順に呼ぶ。
 */
internal class DelayLine(private val delayMs: Long, private val maxBytes: Long) {
    private val frames = ArrayDeque<DelayedFrame>()
    private var startedAtMs = 0L
    private var started = false
    private var needsKeyFrame = true
    private var offsetUs = 0L
    private var newestUs = 0L
    private var headUs = -delayMs * 1_000
    private var steppedAtMs = 0L

    var bytes = 0L
        private set
    var droppedVideo = 0L
        private set
    val isEmpty: Boolean get() = frames.isEmpty()

    /** 最初の絵を出す時刻。まだ何も届いていなければ null。 */
    val firstDueAtMs: Long? get() = if (started) startedAtMs + delayMs else null

    /** 溜めてある長さ。出し切るまでに、およそこれだけかかる。 */
    val remainingMs: Long get() = if (frames.isEmpty()) 0 else ((newestUs - headUs) / 1_000).coerceAtLeast(0)

    /** 決めた遅れより、どれだけ余計に遅れているか。 */
    fun lagMs(nowMs: Long): Long = if (started) ((targetUs(nowMs) - headUs) / 1_000).coerceAtLeast(0) else 0

    fun offer(frame: EncodedFrame, video: VideoFormat?, audio: AudioFormat?, nowMs: Long) {
        val startsHere = frame.kind == Kind.VIDEO && frame.isKeyFrame
        if (needsKeyFrame && !startsHere) {
            if (frame.kind == Kind.VIDEO && started) droppedVideo++
            return
        }
        if (!started) {
            started = true
            startedAtMs = nowMs
            steppedAtMs = nowMs
            offsetUs = -frame.ptsUs
        } else if (frame.ptsUs + offsetUs < newestUs - RESTART_US) {
            offsetUs = maxOf((nowMs - startedAtMs) * 1_000, newestUs + MIN_GAP_US) - frame.ptsUs
        }
        needsKeyFrame = false
        val us = frame.ptsUs + offsetUs
        // 最初の絵より前の音。
        if (us < 0) return
        newestUs = maxOf(newestUs, us)
        frames += DelayedFrame(EncodedFrame(frame.kind, frame.data, us, frame.isKeyFrame), video, audio)
        bytes += frame.data.size
        while (bytes > maxBytes) dropToNextKeyFrame(nowMs, atLeastOne = true)
    }

    /** 前に呼んでから進んだ分を取り出す。[canSend] が false なら進めない。 */
    fun release(nowMs: Long, canSend: Boolean): List<DelayedFrame> {
        val passedMs = (nowMs - steppedAtMs).coerceAtLeast(0)
        steppedAtMs = nowMs
        val target = targetUs(nowMs)
        // 最初の絵の時刻が来るまでは、出すものが無いので、つながっていなくても進む。
        if (!canSend) {
            headUs = maxOf(headUs, minOf(target, 0))
            return emptyList()
        }
        headUs = minOf(target, headUs + (passedMs * 1_000 * CATCH_UP).toLong()).coerceAtLeast(headUs)
        val due = ArrayList<DelayedFrame>()
        while (frames.isNotEmpty() && frames.first().frame.ptsUs <= headUs) due += take()
        return due
    }

    /** つなぎ直した。相手は途中の絵を復号できないので、溜めた中のいちばん古いキーフレームから続ける。 */
    fun restartFromKeyFrame(nowMs: Long) = dropToNextKeyFrame(nowMs, atLeastOne = false)

    /** 溜めたものを手放す。続けて溜めるときは、次のキーフレームから。 */
    fun clear() {
        frames.clear()
        bytes = 0
        needsKeyFrame = true
    }

    private fun targetUs(nowMs: Long) = (nowMs - startedAtMs - delayMs) * 1_000

    private fun dropToNextKeyFrame(nowMs: Long, atLeastOne: Boolean) {
        var first = atLeastOne
        while (frames.isNotEmpty()) {
            val head = frames.first().frame
            if (!first && head.kind == Kind.VIDEO && head.isKeyFrame) break
            first = false
            if (take().frame.kind == Kind.VIDEO) droppedVideo++
        }
        val head = frames.firstOrNull()
        if (head == null) needsKeyFrame = true else headUs = maxOf(headUs, minOf(targetUs(nowMs), head.frame.ptsUs))
    }

    private fun take(): DelayedFrame = frames.removeFirst().also { bytes -= it.frame.data.size }

    companion object {
        /** 遅れを取り戻す速さ。これより速く送ると、細い回線がまた詰まる。 */
        const val CATCH_UP = 1.25

        /** 映像と音の届く順の前後を、作り直しと取り違えない幅。 */
        private const val RESTART_US = 2_000_000L
        private const val MIN_GAP_US = 20_000L
    }
}
