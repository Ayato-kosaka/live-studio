package app.livecaster.media.audio

import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import kotlin.math.ceil

/** ステレオの音の待ち行列。書く側（曲の復号）は空きを待ち、読む側（音のスレッド）は待たない。 */
internal class PcmRing(private val capacityFrames: Int) {
    private val data = FloatArray(capacityFrames * 2)
    private var readAt = 0
    private var frames = 0
    private var closed = false
    private val lock = ReentrantLock()
    private val space = lock.newCondition()

    /** [source] の先頭から [count] フレームを書く。閉じられたら false。 */
    fun write(source: FloatArray, count: Int): Boolean {
        var done = 0
        while (done < count) {
            lock.withLock {
                while (frames == capacityFrames && !closed) space.await()
                if (closed) return false
                val n = minOf(count - done, capacityFrames - frames)
                for (i in 0 until n) {
                    val at = (readAt + frames + i) % capacityFrames * 2
                    data[at] = source[(done + i) * 2]
                    data[at + 1] = source[(done + i) * 2 + 1]
                }
                frames += n
                done += n
            }
        }
        return true
    }

    /** 足りない分は無音で埋める。読めたフレーム数を返す。 */
    fun read(into: FloatArray): Int = lock.withLock {
        val wanted = into.size / 2
        val n = minOf(wanted, frames)
        for (i in 0 until n) {
            val at = (readAt + i) % capacityFrames * 2
            into[i * 2] = data[at]
            into[i * 2 + 1] = data[at + 1]
        }
        into.fill(0f, n * 2)
        readAt = (readAt + n) % capacityFrames
        frames -= n
        space.signalAll()
        n
    }

    fun close() = lock.withLock {
        closed = true
        space.signalAll()
    }
}

/**
 * どんな曲も 48kHz のステレオにそろえる。塊の切れ目で音が飛ばないように、前の塊の終わりを覚えておく。
 * 補間は前後4点（Catmull-Rom）。
 */
internal class Resampler(private val inputRate: Int, private val channels: Int) {
    private val step = inputRate.toDouble() / AudioSpec.SAMPLE_RATE

    /** [history] の中での、次に出す音の位置（入力のフレーム単位）。前後に1点と2点が要る。 */
    private var position = 1.0
    private var history = FloatArray(2)
    private var historyFrames = 1

    init {
        require(inputRate > 0 && channels > 0)
    }

    /** [input] は [channels] 本を交互に並べたもの。3本以上は、先頭の2本（左右）だけを使う。 */
    fun process(input: FloatArray, frames: Int): FloatArray {
        val joined = history.copyOf((historyFrames + frames) * 2)
        for (i in 0 until frames) {
            val left = input[i * channels]
            joined[(historyFrames + i) * 2] = left
            joined[(historyFrames + i) * 2 + 1] = if (channels == 1) left else input[i * channels + 1]
        }
        val total = historyFrames + frames
        // 位置 + 2 点先までそろっている音だけを出し、残りは次の塊を待つ。
        val count = if (position + 2 < total) ceil((total - 2 - position) / step).toInt() else 0
        val out = FloatArray(count * 2)
        for (n in 0 until count) {
            val at = position + n * step
            val i = at.toInt()
            val t = (at - i).toFloat()
            for (c in 0..1) {
                out[n * 2 + c] = interpolate(
                    joined[(i - 1) * 2 + c],
                    joined[i * 2 + c],
                    joined[(i + 1) * 2 + c],
                    joined[(i + 2) * 2 + c],
                    t,
                )
            }
        }
        position += count * step
        val drop = (position.toInt() - 1).coerceIn(0, total)
        history = joined.copyOfRange(drop * 2, total * 2)
        historyFrames = total - drop
        position -= drop
        return out
    }

    private fun interpolate(a: Float, b: Float, c: Float, d: Float, t: Float): Float =
        b + 0.5f * t * (c - a + t * (2 * a - 5 * b + 4 * c - d + t * (3 * (b - c) + d - a)))
}

/**
 * 音の時刻。拾った数を数えて進めつつ、端末の時計にゆっくり合わせる。
 *
 * マイクの 48kHz は、端末の時計とわずかにずれている。数だけで進めると24時間で秒の単位まで口と声がずれ、
 * 時計だけで付けると細かく揺れる。大きく空いたとき（マイクを取り上げられた）は、無音で埋めて追い付く。
 */
internal class AudioPtsClock {
    /** [silenceBlocks] 個の無音を [ptsNs] から並べ、そのあとに今のブロックを置く。[drop] なら今のブロックは古いので捨てる。 */
    data class Slot(val ptsNs: Long, val silenceBlocks: Int = 0, val drop: Boolean = false)

    private var nextNs: Long? = null

    fun place(measuredNs: Long): Slot {
        val expected = nextNs ?: measuredNs
        val diff = measuredNs - expected
        if (diff < -GAP_NS) return Slot(expected, drop = true)
        if (diff > GAP_NS) {
            val silence = (diff / AudioSpec.BLOCK_NS).toInt()
            nextNs = expected + (silence + 1) * AudioSpec.BLOCK_NS
            return Slot(expected, silence)
        }
        nextNs = expected + AudioSpec.BLOCK_NS + (diff / 64).coerceIn(-MAX_SLEW_NS, MAX_SLEW_NS)
        return Slot(expected)
    }

    private companion object {
        const val GAP_NS = 100_000_000L

        /** 1ブロックあたり 0.05ミリ秒まで。 */
        const val MAX_SLEW_NS = 50_000L
    }
}
