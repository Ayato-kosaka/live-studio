package app.livecaster.media.audio

import app.livecaster.core.scene.FeedSource
import app.livecaster.media.input.FeedAudio
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.sqrt

/** 音量を急に変えると「ブツッ」と鳴るので、少しずつ近づける。 */
internal class SmoothGain(initial: Float, private val rampMs: Float = 20f) {
    private var current = initial

    fun next(target: Float): Float {
        val step = 1_000f / (rampMs * AudioSpec.SAMPLE_RATE)
        current = if (target > current) minOf(target, current + step) else maxOf(target, current - step)
        return current
    }
}

/**
 * 声が入っているかの判断。周りの騒がしさを追いかけ、それより十分大きいときだけ声とみなす。
 * 決め打ちの音量にすると、屋外の雑踏でずっと下がりっぱなしになる。
 */
internal class SpeechDetector {
    private var floorDb = -50f
    private var holdBlocks = 0

    fun accept(mic: FloatArray): Boolean {
        var sum = 0.0
        for (v in mic) sum += v * v
        val db = max(-90f, 20 * log10(sqrt(sum / mic.size).toFloat() + 1e-9f))
        // 静かになったらすぐ下げ、騒がしくなってもゆっくりしか上げない（話し声を周りの音と取り違えないため。約1.4dB/秒）。
        floorDb = if (db < floorDb) floorDb + (db - floorDb) * 0.2f else minOf(db, floorDb + 0.03f)
        floorDb = floorDb.coerceIn(-70f, -25f)
        if (db > floorDb + 12f && db > -48f) {
            holdBlocks = HOLD_BLOCKS
        } else if (holdBlocks > 0) {
            holdBlocks--
        }
        return holdBlocks > 0
    }

    private companion object {
        /** 言葉の切れ目で上げ下げしないよう、約0.6秒は下げたままにする。 */
        const val HOLD_BLOCKS = 28
    }
}

/** 声が入っているあいだの BGM の下げ方。下げるのは速く（約0.1秒）、戻すのはゆっくり（約0.8秒）。 */
internal class Ducker {
    private var gain = 1f

    fun next(speaking: Boolean): Float {
        gain += if (speaking) (DUCKED - gain) * DOWN else (1f - gain) * UP
        return gain
    }

    companion object {
        /** 約 -14dB。 */
        const val DUCKED = 0.2f
        private val DOWN = 1 - exp(-1f / (0.04f * AudioSpec.SAMPLE_RATE))
        private val UP = 1 - exp(-1f / (0.3f * AudioSpec.SAMPLE_RATE))
    }
}

/** 外からの音を、それぞれの音量で足し合わせる。音のスレッドだけから使う。 */
internal class FeedMixer {
    private val gains = HashMap<FeedSource, SmoothGain>()
    private val one = FloatArray(AudioSpec.BLOCK * 2)

    fun read(feeds: Map<FeedSource, FeedAudio>, volumes: Map<FeedSource, Float>, out: FloatArray) {
        out.fill(0f)
        if (feeds.isEmpty()) {
            gains.clear()
            return
        }
        for ((source, audio) in feeds) {
            audio.read(one)
            val target = volumes[source] ?: 1f
            // つないだ直後に大きな音がいきなり出ないよう、0 から上げる。
            val gain = gains.getOrPut(source) { SmoothGain(0f) }
            for (i in 0 until one.size / 2) {
                val g = gain.next(target)
                out[i * 2] += one[i * 2] * g
                out[i * 2 + 1] += one[i * 2 + 1] * g
            }
        }
    }
}

/**
 * マイク（モノラル）と BGM・通知・外からの音（ステレオ）を混ぜて、ステレオの16ビットにする。
 * 1ブロック（[AudioSpec.BLOCK]）ずつ、音のスレッドだけから呼ぶ。途中で配列を作らない。
 */
internal class AudioMixer {
    class Block {
        val mic = FloatArray(AudioSpec.BLOCK)

        /** 左右の順に交互。鳴らすものが無ければ 0 で埋めて渡す。 */
        val bgm = FloatArray(AudioSpec.BLOCK * 2)
        val alert = FloatArray(AudioSpec.BLOCK * 2)

        /** 外からの音。音量を掛けて足し合わせたもの。 */
        val feed = FloatArray(AudioSpec.BLOCK * 2)

        /** 動画と曲の貼り付け（F-22）。 */
        val playlist = FloatArray(AudioSpec.BLOCK * 2)
        val out = ShortArray(AudioSpec.BLOCK * 2)
    }

    private val micGain = SmoothGain(1f)
    private val bgmGain = SmoothGain(0f, rampMs = 200f)
    private val alertGain = SmoothGain(1f)
    private val playlistGain = SmoothGain(1f)
    private val speech = SpeechDetector()
    private val ducker = Ducker()

    /** 消音・音量を反映したあとのマイクの最大。0〜1。 */
    var micPeak = 0f
        private set

    fun mix(
        block: Block,
        micTarget: Float,
        bgmTarget: Float,
        duck: Boolean,
        alertTarget: Float = 1f,
        playlistTarget: Float = 1f,
    ) {
        var peak = 0f
        val mic = block.mic
        for (i in mic.indices) {
            mic[i] *= micGain.next(micTarget)
            peak = max(peak, abs(mic[i]))
        }
        micPeak = minOf(1f, peak)
        val speaking = speech.accept(mic) && duck
        for (i in mic.indices) {
            val bgm = bgmGain.next(bgmTarget) * ducker.next(speaking)
            val alert = alertGain.next(alertTarget)
            val playlist = playlistGain.next(playlistTarget)
            for (c in 0..1) {
                val at = i * 2 + c
                val sum = mic[i] + block.bgm[at] * bgm + block.alert[at] * alert + block.feed[at] + block.playlist[at] * playlist
                block.out[at] = toPcm(limit(sum))
            }
        }
    }

    companion object {
        private const val KNEE = 0.8f

        /** 足して1を超えた分を、なめらかに丸める。切り落とすと音が割れる。 */
        fun limit(v: Float): Float {
            val a = abs(v)
            if (a <= KNEE) return v
            val over = (a - KNEE) / (1 - KNEE)
            val limited = KNEE + (1 - KNEE) * (over / (1 + over))
            return if (v < 0) -limited else limited
        }

        private fun toPcm(v: Float): Short = (v * 32_767f).toInt().coerceIn(-32_768, 32_767).toShort()
    }
}
