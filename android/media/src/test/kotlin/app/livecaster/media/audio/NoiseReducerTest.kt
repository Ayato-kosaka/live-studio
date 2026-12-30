package app.livecaster.media.audio

import org.junit.Test
import kotlin.math.PI
import kotlin.math.log10
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.random.Random
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class NoiseReducerTest {
    private val rate = AudioSpec.SAMPLE_RATE

    private fun process(input: FloatArray): FloatArray {
        val reducer = NoiseReducer()
        val out = input.copyOf()
        for (at in out.indices step AudioSpec.BLOCK) {
            val block = out.copyOfRange(at, at + AudioSpec.BLOCK)
            reducer.process(block)
            block.copyInto(out, at)
        }
        return out
    }

    private fun rms(x: FloatArray, from: Int, to: Int) = sqrt((from until to).sumOf { (x[it] * x[it]).toDouble() } / (to - from))

    /** 声の代わり。0.3秒鳴って0.3秒黙る、倍音のある音。 */
    private fun voice(i: Int): Float {
        if (i / (rate * 3 / 10) % 2 == 1) return 0f
        val t = i.toDouble() / rate
        return (0.2 * sin(2 * PI * 180 * t) + 0.1 * sin(2 * PI * 540 * t) + 0.05 * sin(2 * PI * 1_260 * t)).toFloat()
    }

    @Test
    fun 鳴り続ける雑音は小さくなり声は残る() {
        val frames = AudioSpec.BLOCK * 47 * 8
        val random = Random(7)
        val noise = FloatArray(frames) { (random.nextFloat() - 0.5f) * 0.06f }
        val quiet = process(noise)
        val reduction = 20 * log10(rms(quiet, frames / 2, frames) / rms(noise, frames / 2, frames))
        assertTrue(reduction < -10, "雑音だけの所: $reduction dB")

        val mixed = process(FloatArray(frames) { voice(it) + noise[it] })
        // 声との相関を、遅れを合わせて見る。
        var dot = 0.0
        var clean = 0.0
        var got = 0.0
        for (i in frames / 2 until frames) {
            val v = voice(i - NoiseReducer.LATENCY).toDouble()
            dot += v * mixed[i]
            clean += v * v
            got += mixed[i] * mixed[i].toDouble()
        }
        assertTrue(dot / clean > 0.85, "声の大きさ: ${dot / clean}")
        assertTrue(dot / sqrt(clean * got) > 0.98, "声の形: ${dot / sqrt(clean * got)}")
    }

    @Test
    fun 静かな声だけなら形を変えない() {
        val frames = AudioSpec.BLOCK * 47 * 4
        val out = process(FloatArray(frames, ::voice))
        val error = sqrt((frames / 2 until frames).sumOf { (out[it] - voice(it - NoiseReducer.LATENCY)).toDouble().let { d -> d * d } } / (frames / 2))
        assertTrue(error < 0.02, "ずれ: $error")
    }

    @Test
    fun 切っているあいだは何もせず_入切の替わり目で音が跳ねない() {
        val switch = NoiseSwitch()
        val block = FloatArray(AudioSpec.BLOCK) { voice(it) }
        val before = block.copyOf()
        switch.process(block, on = false)
        assertContentEquals(before, block)
        assertFalse(switch.isRunning)
        var last = 0f
        var biggest = 0f
        for (n in 0 until 30) {
            val now = FloatArray(AudioSpec.BLOCK) { 0.3f * sin(2 * PI * 187.5 * (n * AudioSpec.BLOCK + it) / rate).toFloat() }
            switch.process(now, on = n in 5..20)
            for (v in now) {
                biggest = maxOf(biggest, kotlin.math.abs(v - last))
                last = v
            }
        }
        assertFalse(switch.isRunning)
        assertTrue(biggest < 0.05f, "跳ねた大きさ: $biggest")
    }

    @Test
    fun 変換して戻すと元に戻る() {
        val random = Random(1)
        val re = FloatArray(NoiseReducer.SIZE) { random.nextFloat() - 0.5f }
        val im = FloatArray(NoiseReducer.SIZE)
        val original = re.copyOf()
        Fft.forward(re, im)
        Fft.inverse(re, im)
        for (i in re.indices) assertEquals(original[i], re[i], 1e-4f)
    }
}
