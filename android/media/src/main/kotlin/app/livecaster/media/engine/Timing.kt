package app.livecaster.media.engine

import kotlin.math.ceil

/**
 * 映像の時刻を、端末の起動からの経過（消灯中も進む方。`SystemClock.elapsedRealtimeNanos`）にそろえる。
 * 音と同じ時計にしないと、長い配信で口と声がずれる。
 *
 * カメラによって、時刻が別の時計（`System.nanoTime`）で届く。2つの差が変わるのは端末が眠ったときだけなので、都度測って足す。
 */
internal class SourceClock(private val usesBootTime: Boolean) {
    /** 撮ってから届くまでの時間。カメラが止まっているあいだ、同じ遅れで時刻を付け続けるために覚える。 */
    var latencyNs: Long = 0
        private set

    fun toBootTime(timestampNs: Long, nowBootNs: Long, nowMonotonicNs: Long): Long {
        val converted = if (usesBootTime) timestampNs else timestampNs + (nowBootNs - nowMonotonicNs)
        // 機種によっては、申告と違う時計の値や 0 が来る。あり得ない値なら、届いた時刻で代える。
        if (converted > nowBootNs + FUTURE_NS || converted < nowBootNs - MAX_LATENCY_NS) return nowBootNs - latencyNs
        latencyNs = (nowBootNs - converted).coerceAtLeast(0)
        return converted
    }

    private companion object {
        const val FUTURE_NS = 5_000_000L
        const val MAX_LATENCY_NS = 1_000_000_000L
    }
}

/** カメラのコマを、配信のコマ数まで均等に間引く。 */
internal class FramePacer(fps: Int) {
    var fps: Int = fps
        set(value) {
            if (field != value) {
                field = value
                nextNs = null
            }
        }

    val intervalNs: Long get() = 1_000_000_000L / fps

    private var nextNs: Long? = null

    /** この時刻のコマを使うか。 */
    fun accept(timestampNs: Long): Boolean {
        val next = nextNs
        // 届く時刻は数ミリ秒ゆれる。ぴったりで比べると、30fps のカメラから 30fps を取れずに抜けが出る。
        if (next != null && timestampNs < next - intervalNs / 4) return false
        nextNs = if (next == null || timestampNs - next > intervalNs) timestampNs + intervalNs else next + intervalNs
        return true
    }
}

/** 配信の開始を 0 にした時刻を作り、必ず前より大きい値だけを通す（戻ると符号化器も受け手も壊れるため）。 */
internal class PtsGate(private val startNs: Long) {
    private var lastUs: Long? = null

    /**
     * 使えないコマ（開始より前・前のコマ以前・前のコマから [minGapNs] たっていない）なら null。
     * カメラが止まって最後の画を描いていたところへ本物のコマが戻ると、2つの時刻がくっつき、動きが一瞬だけ速く見える。
     */
    fun next(timestampNs: Long, minGapNs: Long = 0): Long? {
        if (timestampNs < startNs) return null
        val us = (timestampNs - startNs) / 1_000
        val last = lastUs
        if (last != null && (us <= last || us - last < minGapNs / 1_000)) return null
        lastUs = us
        return us
    }
}

/**
 * キーフレームの間隔を時刻で守る。符号化器はコマの数で間隔を数えるので、30fps で頼んだ「2秒」は、
 * 熱で 15fps に落ちると4秒になり、YouTube の上限にかかる。
 */
internal class KeyFrameSchedule(intervalSec: Int) {
    private val intervalUs = intervalSec * 1_000_000L
    private var lastKeyUs: Long? = null
    private var requestedAtUs: Long? = null

    fun onEncoded(ptsUs: Long, isKey: Boolean) {
        if (isKey) {
            lastKeyUs = ptsUs
            requestedAtUs = null
        }
    }

    /** いま頼むべきか。頼んだ直後は、届くまで1秒待つ。 */
    fun shouldRequest(ptsUs: Long): Boolean {
        val last = lastKeyUs ?: return false
        if (ptsUs - last < intervalUs) return false
        if (requestedAtUs?.let { ptsUs - it < 1_000_000 } == true) return false
        requestedAtUs = ptsUs
        return true
    }
}

/** 更新頻度の上限（ウィジェット用）。0 なら1度も通さない。 */
internal class RateLimiter {
    private var lastNs: Long? = null

    fun tryAcquire(nowNs: Long, maxPerSec: Int): Boolean {
        if (maxPerSec <= 0) return false
        val interval = 1_000_000_000L / maxPerSec
        // 映像のコマに合わせて呼ばれるので、少し早くても通す。待つと次のコマまで延び、上限の半分しか出ない。
        if (lastNs?.let { nowNs - it < interval - interval / 4 } == true) return false
        lastNs = nowNs
        return true
    }
}

/** 直近の値の95パーセンタイル。 */
internal class RollingPercentile(private val capacity: Int = 300) {
    private val values = ArrayDeque<Float>(capacity)

    @Synchronized
    fun add(value: Float) {
        if (values.size == capacity) values.removeFirst()
        values.addLast(value)
    }

    @Synchronized
    fun p95(): Float? {
        if (values.isEmpty()) return null
        val sorted = values.sorted()
        return sorted[(ceil(sorted.size * 0.95).toInt() - 1).coerceAtLeast(0)]
    }

    @Synchronized
    fun clear() = values.clear()
}

/** 数が進まなくなったことを見つける。 */
internal class StallDetector(private val limitMs: Long) {
    private var last: Long? = null
    private var movedAtMs = 0L

    /** [count] が [limitMs] のあいだ変わっていなければ true。 */
    fun isStalled(count: Long, nowMs: Long): Boolean {
        if (count != last) {
            last = count
            movedAtMs = nowMs
        }
        return nowMs - movedAtMs >= limitMs
    }

    /** ここから数え直す。 */
    fun reset() {
        last = null
    }
}

/** 続けて失敗したときに、間隔を延ばしながらやり直す。 */
internal class Backoff(private val firstMs: Long, private val maxMs: Long) {
    private var nextMs = firstMs

    fun next(): Long = nextMs.also { nextMs = (nextMs * 2).coerceAtMost(maxMs) }

    fun reset() {
        nextMs = firstMs
    }
}
