package app.livecaster.core.control

import org.junit.Test
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * 判断の結果が次の入力に返ってくる、輪になった動き。回線と熱は簡単な計算の模型で、**実機の結果ではない**。
 * 発散しない・行ったり来たりしない、という形だけを確かめる。
 */
class ClosedLoopTest {
    private class Link(val capacityKbps: (Int) -> Int) {
        private var queuedKbit = 0.0
        private var dropped = 0L

        /** 1秒ぶん。溜まりが3秒を超えたら、送る側が古い映像を捨てる。 */
        fun second(t: Int, videoKbps: Int): NetworkInput {
            val produced = videoKbps + 128.0
            val capacity = capacityKbps(t).toDouble()
            val sent = min(queuedKbit + produced, capacity)
            queuedKbit += produced - sent
            var queuedMs = (queuedKbit / produced * 1_000).toLong()
            if (queuedMs > 3_000) {
                queuedKbit = produced * 0.5
                queuedMs = 500
                dropped += 60
            }
            return NetworkInput(t * 1_000L, true, max(queuedMs, 40), (queuedKbit * 125).toLong(), sent.toInt(), dropped)
        }
    }

    private class Run(val states: List<QualityState>, val inputs: List<NetworkInput>) {
        fun changes(part: IntRange) = part.drop(1).count { states[it].videoBitrateKbps != states[it - 1].videoBitrateKbps }
    }

    private fun drive(seconds: Int, capacityKbps: (Int) -> Int): Run {
        val controller = DefaultQualityController(QualityConfig())
        val link = Link(capacityKbps)
        val inputs = mutableListOf<NetworkInput>()
        val states = List(seconds) { t ->
            val input = link.second(t, controller.state.videoBitrateKbps).also(inputs::add)
            controller.accept(input)
        }
        return Run(states, inputs)
    }

    @Test
    fun 細い回線では_さばける量に落ち着き_何度も上下しない() {
        val run = drive(3_600) { 2_600 }
        // 上げてみては詰まるのをくり返さない（待ちが延びるので、後の30分は数えるほど）。
        assertTrue(run.changes(1_800 until 3_600) <= 12, "${run.changes(1_800 until 3_600)} 回")
        val later = run.states.drop(60)
        assertTrue(later.count { it.videoBitrateKbps <= 2_600 } >= later.size * 95 / 100)
        assertTrue(later.map { it.videoBitrateKbps }.average() >= 1_300)
        assertTrue(later.all { it.fps == 30 })
    }

    @Test
    fun 急に細くなっても_10秒で溜まりが増えなくなる() {
        val run = drive(300) { t -> if (t < 60) 9_000 else 1_800 }
        assertTrue(run.inputs.subList(70, 300).all { it.queuedMs < 3_000 })
        assertTrue(run.states.subList(70, 110).all { it.videoBitrateKbps <= 1_700 })
    }

    @Test
    fun 回線が戻れば_10分以内に選んだ画質へ戻る() {
        val run = drive(1_200) { t -> if (t in 60 until 180) 700 else 9_000 }
        assertEquals(QualityConfig.FLOOR_FPS, run.states[175].fps)
        assertEquals(6_000 to 30, run.states[180 + 600].let { it.videoBitrateKbps to it.fps })
        assertEquals(emptySet(), run.states.last().limits)
    }

    /**
     * 熱の模型は「上昇幅が飽和する・時定数30分」。画質を落とすほど発熱が減るとする（減り方は仮の数）。
     */
    private fun heat(ambientC: Double, minutes: Int): List<QualityState> {
        val controller = DefaultQualityController(QualityConfig())
        var battery = ambientC + 3
        return List(minutes * 6) { i ->
            val load = when (controller.state.resolution) {
                Resolution.P1440 -> 1.6
                Resolution.P1080 -> if (controller.state.fps == 30) 1.0 else 0.85
                Resolution.P720 -> 0.65
                Resolution.P480 -> 0.4
            }
            val settle = ambientC + 20 * load
            battery = settle + (battery - settle) * exp(-10.0 / 1_800)
            controller.accept(ThermalInput(i * 10_000L, ThermalStatus.NONE, batteryC = battery.toFloat()))
        }
    }

    @Test
    fun 夏の35度で4時間でも_解像度を何度も行き来しない() {
        val states = heat(35.0, 240)
        val switches = states.zipWithNext().count { (a, b) -> a.resolution != b.resolution }
        assertTrue(states.any { it.thermalLevel >= ThermalLevel.HOT })
        // 符号化器の作り直しは視聴者の画が乱れるので、平均して10分に1回より少ないこと。
        assertTrue(switches <= 24, "$switches 回")
    }

    @Test
    fun 涼しい部屋なら_2時間ずっと1080pのまま() {
        assertTrue(heat(18.0, 120).all { it.resolution == Resolution.P1080 && it.fps == 30 })
    }
}
