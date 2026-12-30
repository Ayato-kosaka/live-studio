package app.livecaster.media.input.feed

import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * 届いた絵を、いつ出すかを決める。無線では届く間隔が揺れるので、いちばん早く届いた回を基準に [delayUs] だけ遅らせて出す。
 * 基準は直近の10〜20秒で取り直すので、送り手の時計が少し速い・遅いのにも付いていく。どのスレッドから呼んでもよい。
 */
internal class PlayoutClock(private val delayUs: Long) {
    private var windowStartUs = 0L
    private var currentMin: Long? = null
    private var previousMin: Long? = null

    /** 送り手の時刻 [ptsUs] のものが、いま届いた。 */
    @Synchronized
    fun onArrival(ptsUs: Long, nowUs: Long) {
        val offset = nowUs - ptsUs
        val base = base()
        // 送り手がつなぎ直した・時刻を付け直した。前の基準は使えない。
        if (base != null && (offset - base > JUMP_US || base - offset > JUMP_US)) reset()
        if (currentMin == null || nowUs - windowStartUs > WINDOW_US) {
            previousMin = currentMin
            currentMin = offset
            windowStartUs = nowUs
        }
        currentMin = minOf(offset, checkNotNull(currentMin))
    }

    /** あとどれだけ待って出すか。0 ならすぐ。 */
    @Synchronized
    fun waitUs(ptsUs: Long, nowUs: Long): Long {
        val base = base() ?: return 0
        return (ptsUs + base + delayUs - nowUs).coerceIn(0, MAX_WAIT_US)
    }

    @Synchronized
    fun reset() {
        currentMin = null
        previousMin = null
    }

    private fun base(): Long? {
        val current = currentMin ?: return null
        return minOf(current, previousMin ?: current)
    }

    private companion object {
        const val WINDOW_US = 10_000_000L
        const val JUMP_US = 2_000_000L
        const val MAX_WAIT_US = 1_000_000L
    }
}

/**
 * 届いた音を少し溜めてから出す。48kHz・ステレオ。書く側も読む側も待たない。
 *
 * [targetFrames] まで溜まってから出し始め、空になったらまた溜め直す（届くのが揺れるたびに細かく途切れるのを防ぐ）。
 * 相手の時計が速くて [maxFrames] を超えたら、古い方を捨てて [targetFrames] に戻す（遅れが積もらないように）。
 */
internal class JitterBuffer(private val targetFrames: Int, private val maxFrames: Int) {
    private val data = FloatArray(maxFrames * 2)
    private var readAt = 0
    private var frames = 0
    private var filling = true
    private val lock = ReentrantLock()

    init {
        require(targetFrames in 1..maxFrames)
    }

    fun write(source: FloatArray, count: Int) = lock.withLock {
        // 1度に入り切らない量は、新しい方だけを残す。
        val from = (count - maxFrames).coerceAtLeast(0)
        val adding = count - from
        if (frames + adding > maxFrames) drop(frames - (targetFrames - adding).coerceAtLeast(0))
        for (i in 0 until adding) {
            val at = (readAt + frames + i) % maxFrames * 2
            data[at] = source[(from + i) * 2]
            data[at + 1] = source[(from + i) * 2 + 1]
        }
        frames += adding
        if (frames >= targetFrames) filling = false
    }

    /** 足りない分は無音。 */
    fun read(out: FloatArray) = lock.withLock {
        val wanted = out.size / 2
        val count = if (filling) 0 else minOf(wanted, frames)
        for (i in 0 until count) {
            val at = (readAt + i) % maxFrames * 2
            out[i * 2] = data[at]
            out[i * 2 + 1] = data[at + 1]
        }
        out.fill(0f, count * 2)
        drop(count)
        if (count < wanted) filling = true
    }

    fun clear() = lock.withLock {
        drop(frames)
        filling = true
    }

    private fun drop(count: Int) {
        readAt = (readAt + count) % maxFrames
        frames -= count
    }
}
