package app.livecaster.media.audio

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * マイクの雑音を減らす（F-29）。風・車・空調のように鳴り続ける音を、音の高さごとに見分けて小さくする。
 *
 * 声は大きさがたえず変わるので、「ここ1〜2秒でいちばん静かだったとき」を雑音の大きさとみなし、それに近い分だけを引く。
 * 引きすぎると水の中のような音になるので、[FLOOR] より小さくはしない。
 * 端末の機能（NoiseSuppressor）は、有る機種と無い機種・効き方の違いが大きいので使わない。
 *
 * 音は [LATENCY] だけ遅れる（約11ミリ秒）。口の動きとのずれが分かる長さではない。
 * 音のスレッドだけから使う。途中で配列を作らない。
 */
internal class NoiseReducer {
    private val history = FloatArray(SIZE)
    private val overlap = FloatArray(SIZE)
    private val re = FloatArray(SIZE)
    private val im = FloatArray(SIZE)

    private val smoothed = FloatArray(BINS)
    private val lowest = FloatArray(BINS)
    private val lowestNext = FloatArray(BINS)
    private val gains = FloatArray(BINS)

    /** 直前の回に残した大きさ（雑音を1とする）。 */
    private val kept = FloatArray(BINS)
    private var frames = 0

    /** 1ブロックを書き換える。長さは [HOP] の倍数。 */
    fun process(mic: FloatArray) {
        for (at in mic.indices step HOP) {
            history.copyInto(history, 0, HOP, SIZE)
            mic.copyInto(history, SIZE - HOP, at, at + HOP)
            for (i in 0 until SIZE) {
                re[i] = history[i] * WINDOW[i]
                im[i] = 0f
            }
            Fft.forward(re, im)
            shape()
            Fft.inverse(re, im)
            for (i in 0 until SIZE) overlap[i] += re[i] * WINDOW[i]
            overlap.copyInto(mic, at, 0, HOP)
            overlap.copyInto(overlap, 0, HOP, SIZE)
            overlap.fill(0f, SIZE - HOP, SIZE)
        }
    }

    private fun shape() {
        val restart = frames % TRACK_FRAMES == 0
        for (k in 0 until BINS) {
            val power = re[k] * re[k] + im[k] * im[k]
            smoothed[k] = if (frames == 0) power else SMOOTH * smoothed[k] + (1 - SMOOTH) * power
            // 見張る窓を2つずらして持ち、騒がしさが増えたときも、窓2つぶんの長さで追い付く。
            if (restart) {
                lowest[k] = if (frames == 0) smoothed[k] else min(lowestNext[k], smoothed[k])
                lowestNext[k] = smoothed[k]
            } else {
                lowest[k] = min(lowest[k], smoothed[k])
                lowestNext[k] = min(lowestNext[k], smoothed[k])
            }
            // いちばん静かな瞬間は、雑音の平均より小さい。その分を足し戻す。
            val noise = lowest[k] * BIAS
            if (power <= 0f || noise <= 0f) {
                gains[k] = if (power <= 0f) FLOOR else 1f
                kept[k] = 0f
                continue
            }
            // 声と雑音の比を、直前に残した量と混ぜて見積もる。いまの1回だけで決めると、雑音の揺れが鈴のような音で残る。
            val ratio = power / noise
            val speech = MEMORY * kept[k] + (1 - MEMORY) * max(0f, ratio - 1)
            val gain = max(FLOOR, speech / (1 + speech))
            gains[k] = gain
            kept[k] = gain * gain * ratio
        }
        for (k in 0 until BINS) {
            // 隣とならす。1本だけ残った高さが、鈴のような音になるため。
            val g = (gains[max(0, k - 1)] + 2 * gains[k] + gains[min(BINS - 1, k + 1)]) / 4
            re[k] *= g
            im[k] *= g
            if (k in 1..<SIZE / 2) {
                re[SIZE - k] *= g
                im[SIZE - k] *= g
            }
        }
        frames++
    }

    companion object {
        const val SIZE = 1_024
        const val HOP = SIZE / 2
        const val LATENCY = SIZE - HOP
        private const val BINS = SIZE / 2 + 1

        /** 約 -16dB。 */
        const val FLOOR = 0.16f
        private const val BIAS = 2.8f
        private const val SMOOTH = 0.8f
        private const val MEMORY = 0.94f

        /** 約1.3秒。息継ぎが1回は入る長さ。 */
        private const val TRACK_FRAMES = 120

        /** 2回掛けて重ねると、ちょうど1になる形。 */
        private val WINDOW = FloatArray(SIZE) { sin(PI * (it + 0.5) / SIZE).toFloat() }
    }
}

/** 長さ [NoiseReducer.SIZE] のフーリエ変換。 */
internal object Fft {
    private const val SIZE = NoiseReducer.SIZE
    private const val BITS = 10
    private val COS = FloatArray(SIZE / 2) { cos(2 * PI * it / SIZE).toFloat() }
    private val SIN = FloatArray(SIZE / 2) { sin(2 * PI * it / SIZE).toFloat() }
    private val REVERSED = IntArray(SIZE) { Integer.reverse(it) ushr (32 - BITS) }

    fun forward(re: FloatArray, im: FloatArray) = transform(re, im, sign = -1f)

    fun inverse(re: FloatArray, im: FloatArray) {
        transform(re, im, sign = 1f)
        for (i in re.indices) {
            re[i] /= SIZE
            im[i] /= SIZE
        }
    }

    private fun transform(re: FloatArray, im: FloatArray, sign: Float) {
        for (i in 0 until SIZE) {
            val j = REVERSED[i]
            if (j <= i) continue
            re[i] = re[j].also { re[j] = re[i] }
            im[i] = im[j].also { im[j] = im[i] }
        }
        var half = 1
        while (half < SIZE) {
            val stride = SIZE / 2 / half
            for (start in 0 until SIZE step half * 2) {
                for (k in 0 until half) {
                    val c = COS[k * stride]
                    val s = SIN[k * stride] * sign
                    val a = start + k
                    val b = a + half
                    val x = re[b] * c - im[b] * s
                    val y = re[b] * s + im[b] * c
                    re[b] = re[a] - x
                    im[b] = im[a] - y
                    re[a] += x
                    im[a] += y
                }
            }
            half *= 2
        }
    }
}

/**
 * [NoiseReducer] の入切。切っているあいだは何も計算しない。替わり目の1ブロックだけ、前と後を混ぜてつなぐ
 * （遅れのある音と無い音を急に替えると、音が飛んで聞こえる）。
 */
internal class NoiseSwitch {
    private var reducer: NoiseReducer? = null
    private val dry = FloatArray(AudioSpec.BLOCK)

    val isRunning get() = reducer != null

    fun process(mic: FloatArray, on: Boolean) {
        val running = reducer
        if (!on && running == null) return
        val current = running ?: NoiseReducer().also { reducer = it }
        val changing = on != (running != null)
        if (changing) mic.copyInto(dry)
        current.process(mic)
        if (!changing) return
        for (i in mic.indices) {
            val t = (i + 1f) / mic.size
            val wet = if (on) t else 1 - t
            mic[i] = mic[i] * wet + dry[i] * (1 - wet)
        }
        if (!on) reducer = null
    }
}
