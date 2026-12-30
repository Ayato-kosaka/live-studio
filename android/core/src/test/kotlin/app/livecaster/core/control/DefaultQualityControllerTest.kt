package app.livecaster.core.control

import app.livecaster.core.testdata.ControlCase
import app.livecaster.core.testdata.ControlTrace
import app.livecaster.core.testdata.TestData
import kotlinx.serialization.builtins.ListSerializer
import org.junit.Test
import java.io.File
import kotlin.random.Random
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class DefaultQualityControllerTest {
    @Test
    fun 共有の見本どおりに判断する() {
        val wrong = ControlCase.all().flatMap { it.run(DefaultQualityController(it.config)) }
        assertEquals(emptyList(), wrong, wrong.joinToString("\n"))
    }

    /** 判断を意図して変えたときは、書き出された changes を読んで確かめてから、見本を直す。 */
    @Test
    fun 長い流れでも_変わる時点と中身が見本と1つ残らず同じ() {
        val wrong = ControlTrace.all().mapIndexedNotNull { i, trace ->
            val actual = trace.changesOf(DefaultQualityController(trace.config))
            if (actual == trace.changes) return@mapIndexedNotNull null
            val out = File("build/control-trace").apply { mkdirs() }.resolve("$i.json")
            out.writeText(TestData.strictJson.encodeToString(ListSerializer(ControlTrace.Change.serializer()), actual))
            val first = actual.zip(trace.changes).firstOrNull { (a, e) -> a != e }
            "${trace.name}: 最初の違い $first、いまの結果は全部で ${actual.size} 件（${out.absolutePath}）"
        }
        assertEquals(emptyList(), wrong)
    }

    @Test
    fun 時刻が戻った入力でも落ちず_待ちを短くしない() {
        val controller = DefaultQualityController(QualityConfig())
        controller.accept(ThermalInput(100_000, batteryC = 43f))
        controller.accept(ThermalInput(101_000, batteryC = 36f))
        controller.accept(TickInput(50_000))
        assertEquals(ThermalLevel.HOT, controller.accept(TickInput(160_999)).thermalLevel)
        assertEquals(ThermalLevel.WARM, controller.accept(TickInput(161_000)).thermalLevel)
    }

    @Test
    fun 数でない値は_取れなかったのと同じに扱う() {
        val controller = DefaultQualityController(QualityConfig())
        for (bad in listOf(Float.NaN, Float.POSITIVE_INFINITY, Float.NEGATIVE_INFINITY)) {
            val state = controller.accept(ThermalInput(0, ThermalStatus.NONE, headroom = bad, batteryC = bad))
            assertEquals(ThermalLevel.NORMAL, state.thermalLevel)
        }
    }

    @Test
    fun 変わらなければ_同じ値をそのまま返す() {
        val controller = DefaultQualityController(QualityConfig())
        val before = controller.state
        assertTrue(before === controller.accept(TickInput(1_000)))
    }

    // ---- 性質の試験。どんな入力でも守ること ----

    @Test
    fun どんな入力でも_下限を下回らず_選んだ画質を超えない() = forRandomRuns { config, inputs ->
        val controller = DefaultQualityController(config)
        for (input in inputs) {
            val s = controller.accept(input)
            assertTrue(s.fps in QualityConfig.FLOOR_FPS..config.target.fps, "$s")
            assertTrue(s.videoBitrateKbps in config.minBitrateKbps..config.target.videoBitrateKbps, "$s")
            assertTrue(s.resolution <= config.target.resolution, "$s")
            // 0 にすると通知が止まったままになる。停止に当たる値はどこにも出さない。
            assertTrue(s.widgetFps in 1..config.widgetFps, "$s")
        }
    }

    @Test
    fun CRITICALが続いても_配信できる画質を返し続ける() = forRandomRuns { config, inputs ->
        val controller = DefaultQualityController(config)
        val last = inputs.last().atMs
        inputs.forEach(controller::accept)
        repeat(1_000) { i ->
            val s = controller.accept(ThermalInput(last + i * 10_000L, ThermalStatus.SHUTDOWN, 3f, 60f))
            assertEquals(ThermalLevel.CRITICAL, s.thermalLevel)
            assertEquals(Resolution.P480, s.resolution)
            assertEquals(QualityConfig.FLOOR_FPS, s.fps)
            assertTrue(s.videoBitrateKbps >= config.minBitrateKbps)
        }
    }

    /**
     * 熱だけ・回線だけの入力で見る。両方を混ぜると、片方の回復が、もう片方の悪化の直後に当たることがあり、それは正しい。
     */
    @Test
    fun 悪い入力から60秒たたずに上がらない_熱() = assertRaisesHappen { config, inputs ->
        var raises = 0
        val controller = DefaultQualityController(config)
        var before = controller.state
        var lastBadAt: Long? = null
        for (input in inputs.filterNot { it is NetworkInput }) {
            // いまの段と同じかそれより熱い値が1つでもあれば「悪い」。境目の差は見ない（実装より甘くしない）。
            if (input is ThermalInput && roughLevel(input, config.thermal) >= before.thermalLevel) lastBadAt = input.atMs
            val after = controller.accept(input)
            if (after.isBetterThan(before)) {
                val quiet = input.atMs - (lastBadAt ?: 0)
                assertTrue(quiet >= 60_000, "${input.atMs}: ${quiet}ms で $before から $after へ上げた")
                assertEquals(before.thermalLevel.ordinal - 1, after.thermalLevel.ordinal, "1段ずつ")
                // 次の1段も、また60秒。
                lastBadAt = input.atMs
                raises++
            }
            before = after
        }
        raises
    }

    @Test
    fun 悪い入力から60秒たたずに上がらない_回線() = assertRaisesHappen { config, inputs ->
        var raises = 0
        val controller = DefaultQualityController(config)
        var before = controller.state
        var lastBadAt = 0L
        var dropped = 0L
        for (input in inputs.filterIsInstance<NetworkInput>()) {
            val bad = !input.connected || input.queuedMs > 300 || input.droppedVideoFrames > dropped
            dropped = input.droppedVideoFrames
            if (bad) lastBadAt = input.atMs
            val after = controller.accept(input)
            if (after.isBetterThan(before)) {
                assertTrue(input.atMs - lastBadAt >= 60_000, "${input.atMs}: $before から $after へ早く上げた")
                val moved = listOf(after.fps != before.fps, after.videoBitrateKbps != before.videoBitrateKbps)
                assertEquals(1, moved.count { it }, "1段ずつ")
                assertTrue(after.videoBitrateKbps <= before.videoBitrateKbps * 3 / 2)
                lastBadAt = input.atMs
                raises++
            }
            before = after
        }
        raises
    }

    @Test
    fun 詰まり始めてから_ビットレートが下限に着くまでコマ数を落とさない() = forRandomRuns { config, inputs ->
        val controller = DefaultQualityController(config)
        var before = controller.state
        for (input in inputs.filterIsInstance<NetworkInput>()) {
            val after = controller.accept(input)
            if (after.fps < before.fps) assertEquals(config.minBitrateKbps, after.videoBitrateKbps)
            before = after
        }
    }

    @Test
    fun 同じ入力なら必ず同じ結果() = forRandomRuns(runs = 20) { config, inputs ->
        val a = DefaultQualityController(config)
        val b = DefaultQualityController(config)
        assertEquals(inputs.map(a::accept), inputs.map(b::accept))
    }

    @Test
    fun 熱くなるほど_どの欄も軽くなるか同じ() {
        for ((lighter, heavier) in ThermalStep.entries.zipWithNext()) {
            assertTrue(heavier.level >= lighter.level)
            assertTrue(heavier.widgetFps <= lighter.widgetFps)
            assertTrue(heavier.beauty <= lighter.beauty)
            assertTrue(heavier.preview <= lighter.preview)
            assertTrue(heavier.fps <= lighter.fps)
            assertTrue(heavier.resolution <= lighter.resolution)
        }
    }

    /** 仕様4章の順（ウィジェット → 美肌 → プレビュー → コマ数 → 解像度）で、後のものだけが先に落ちることは無い。 */
    @Test
    fun 落とす順は仕様どおり() {
        val full = ThermalStep.NORMAL
        for (step in ThermalStep.entries) {
            val lowered = listOf(
                step.widgetFps < full.widgetFps,
                step.beauty < full.beauty,
                step.preview < full.preview,
                step.fps < 30,
                step.resolution < full.resolution,
            )
            assertEquals(lowered.sortedDescending(), lowered, step.name)
        }
    }

    private fun QualityState.isBetterThan(o: QualityState) =
        thermalLevel < o.thermalLevel || resolution > o.resolution || fps > o.fps || videoBitrateKbps > o.videoBitrateKbps ||
            widgetFps > o.widgetFps || beauty > o.beauty || preview > o.preview

    private fun roughLevel(i: ThermalInput, t: ThermalThresholds): ThermalLevel {
        val status = listOfNotNull(i.status, i.cameraStatus).maxOrNull() ?: ThermalStatus.NONE
        val battery = i.batteryC ?: 0f
        val headroom = i.headroom ?: 0f
        return when {
            status >= ThermalStatus.CRITICAL || battery >= t.criticalBatteryC || headroom >= t.criticalHeadroom -> ThermalLevel.CRITICAL
            status >= ThermalStatus.SEVERE || battery >= t.hotBatteryC || headroom >= t.hotHeadroom -> ThermalLevel.HOT
            status >= ThermalStatus.LIGHT || battery >= t.warmBatteryC || headroom >= t.warmHeadroom -> ThermalLevel.WARM
            else -> ThermalLevel.NORMAL
        }
    }

    /** 上がる場面が1度も無いまま「守っている」と通ってしまわないように、上がった回数も見る。 */
    private fun assertRaisesHappen(countRaises: (QualityConfig, List<ControlInput>) -> Int) {
        var total = 0
        forRandomRuns { config, inputs -> total += countRaises(config, inputs) }
        assertTrue(total >= 500, "上がった場面が $total 回しか無い")
    }

    /** 失敗したら同じ種で再現できるように、種を文に入れる。 */
    private fun forRandomRuns(runs: Int = 300, check: (QualityConfig, List<ControlInput>) -> Unit) {
        repeat(runs) { seed ->
            val random = Random(seed)
            val config = randomConfig(random)
            try {
                check(config, randomInputs(random))
            } catch (e: AssertionError) {
                throw AssertionError("seed=$seed: ${e.message}", e)
            }
        }
    }

    private fun randomConfig(r: Random): QualityConfig {
        val kbps = r.nextInt(300, 12_000)
        val min = r.nextInt(1, minOf(kbps, 2_000) + 1)
        return QualityConfig(
            target = QualityTarget(Resolution.entries.random(r), r.nextInt(QualityConfig.FLOOR_FPS, 61), kbps),
            startBitrateKbps = r.nextInt(min, kbps + 1),
            minBitrateKbps = min,
            widgetFps = r.nextInt(1, QualityConfig.MAX_WIDGET_FPS + 1),
        )
    }

    /** 荒れた時間と落ち着いた時間を交互に作る。荒れっぱなしだと、上がる場面が1度も試されないため。 */
    private fun randomInputs(r: Random): List<ControlInput> {
        var at = 0L
        var dropped = 0L
        return List(1_500) { i ->
            val calm = (i / 250) % 2 == 1
            // 落ち着いた時間は、測定が途切れたとみなされる5秒より短い間隔にする。
            at += if (calm) listOf(0L, 10L, 700L, 1_000L, 1_000L, 1_300L).random(r) else listOf(0L, 10L, 1_000L, 5_000L, 12_000L).random(r)
            when (r.nextInt(10)) {
                in 0..2 -> ThermalInput(
                    at,
                    status = if (calm) ThermalStatus.NONE else ThermalStatus.entries.random(r).takeIf { r.nextBoolean() },
                    headroom = (r.nextFloat() * if (calm) 0.5f else 1.5f).takeIf { r.nextInt(3) > 0 },
                    batteryC = (25 + r.nextFloat() * if (calm) 10 else 30).takeIf { r.nextInt(3) > 0 },
                    cameraStatus = ThermalStatus.entries.random(r).takeIf { !calm && r.nextInt(4) == 0 },
                )
                in 3..8 -> {
                    if (!calm && r.nextInt(6) == 0) dropped += r.nextInt(1, 60)
                    NetworkInput(
                        at,
                        connected = calm || r.nextInt(12) > 0,
                        queuedMs = if (calm) r.nextLong(0, 301) else r.nextLong(0, 5_000),
                        queuedBytes = r.nextLong(0, 5_000_000),
                        sentKbps = r.nextInt(0, 12_000),
                        droppedVideoFrames = dropped,
                    )
                }
                else -> TickInput(at)
            }
        }
    }
}
