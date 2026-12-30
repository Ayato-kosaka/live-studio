package app.livecaster.core.profile

import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.control.ThermalThresholds
import app.livecaster.core.scene.EffectSettings
import app.livecaster.core.testdata.ProfileCase
import org.junit.Test
import kotlin.math.abs
import kotlin.random.Random
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class DefaultPersonalizerTest {
    private val personalizer = DefaultPersonalizer()

    private fun outcome(n: Int, durationSec: Long = 7_200) = SessionOutcome(n * 86_400_000L, durationSec, QualityTarget())

    @Test
    fun 共有の見本どおりに提案する() {
        val wrong = ProfileCase.all().flatMap { it.run(personalizer) }
        assertEquals(emptyList(), wrong, wrong.joinToString("\n"))
    }

    @Test
    fun 学んだ回は新しい順に_50件まで残る() {
        val learned = (1..60).shuffled(Random(1)).fold(StreamProfile()) { p, n -> personalizer.learn(p, outcome(n)) }
        assertEquals((60 downTo 11).map { it * 86_400_000L }, learned.outcomes.map { it.startedAtEpochMs })
    }

    @Test
    fun 短い試し撮りは学ばない() {
        assertEquals(0, personalizer.learn(StreamProfile(), outcome(1, durationSec = 299)).outcomes.size)
        assertEquals(1, personalizer.learn(StreamProfile(), outcome(1, durationSec = 300)).outcomes.size)
    }

    @Test
    fun 切っている間は学ばず_前の履歴も変えない() {
        val off = StreamProfile(enabled = false, outcomes = listOf(outcome(1)))
        assertEquals(off, personalizer.learn(off, outcome(2)))
    }

    @Test
    fun 同じ配信を2度渡しても_1回ぶんとして数える() {
        val once = personalizer.learn(StreamProfile(), outcome(1, 600))
        val twice = personalizer.learn(once, outcome(1, 7_200))
        assertEquals(listOf(7_200L), twice.outcomes.map { it.durationSec })
    }

    @Test
    fun 遠隔で変えた境目を元にして_そこから下げる() {
        val base = ThermalThresholds(warmBatteryC = 38f, hotBatteryC = 41f, criticalBatteryC = 44f)
        val profile = StreamProfile(outcomes = List(4) { outcome(it).copy(batteryCAtSevere = 40f) })
        val config = DefaultPersonalizer(base, widgetFps = 10).suggest(profile, StartContext(NetworkKind.WIFI)).config
        assertEquals(listOf(36f, 39f, 42f), with(config.thermal) { listOf(warmBatteryC, hotBatteryC, criticalBatteryC) })
        assertEquals(10, config.widgetFps)
    }

    /** 履歴のどの1回をどんな値に置き換えても、既定値へ寄せた分より大きくは動かない。 */
    @Test
    fun 普通の履歴に異常な1回が混ざっても_大きく振れない() {
        repeat(500) { seed ->
            val r = Random(seed)
            val usual = r.nextInt(1_500, 6_000)
            val normal = List(r.nextInt(5, 12)) { n ->
                outcome(n).copy(networks = listOf(NetworkOutcome(NetworkKind.CELLULAR, 7_000, usual + r.nextInt(-100, 100))))
            }
            val broken = normal.toMutableList().also {
                it[r.nextInt(it.size)] = it[0].copy(
                    networks = listOf(NetworkOutcome(NetworkKind.CELLULAR, 7_000, listOf(0, 1, 100, 90_000).random(r))),
                    maxThermalLevel = ThermalLevel.CRITICAL,
                    secondsToLevel = mapOf(ThermalLevel.CRITICAL to 1L),
                    batteryCAtSevere = listOf(-100f, 30f, 200f, Float.NaN).random(r),
                )
            }
            val context = StartContext(NetworkKind.CELLULAR)
            val a = personalizer.suggest(StreamProfile(outcomes = normal), context).config
            val b = personalizer.suggest(StreamProfile(outcomes = broken), context).config
            assertEquals(a.target, b.target, "seed=$seed")
            assertEquals(a.thermal, b.thermal, "seed=$seed")
            // 設定の9割を境に「回線の限界は見えていない」とみなすので、そこをまたぐ1段ぶん（約2割）までは動く。
            assertTrue(abs(a.startBitrateKbps - b.startBitrateKbps) <= 1_300, "seed=$seed: $a と $b")
        }
    }

    /** どんな履歴でも、利用者の設定を超えず、設定の型の決まり（作れないと投げる）を破らない。 */
    @Test
    fun でたらめな履歴でも_利用者の設定の内に収まる() {
        repeat(1_000) { seed ->
            val r = Random(seed)
            val profile = StreamProfile(outcomes = List(r.nextInt(0, 20)) { randomOutcome(r) })
            val user = randomTarget(r)
            val context = StartContext(
                NetworkKind.entries.random(r),
                listOf(null, 20f, 35f, 45f, Float.NaN).random(r),
                r.nextBoolean(),
                user,
            )
            val s = personalizer.suggest(profile, context)
            assertTrue(s.config.target.resolution <= user.resolution)
            assertTrue(s.config.target.resolution >= minOf(user.resolution, Resolution.P720))
            assertTrue(s.config.target.fps <= user.fps)
            assertTrue(s.config.target.videoBitrateKbps <= user.videoBitrateKbps)
            assertTrue(s.config.thermal.hotBatteryC in 37f..42f)
            assertEquals(s, personalizer.suggest(profile, context))
        }
    }

    private fun randomTarget(r: Random) = QualityTarget(Resolution.entries.random(r), r.nextInt(15, 61), r.nextInt(1, 20_000))

    private fun randomOutcome(r: Random) = SessionOutcome(
        startedAtEpochMs = r.nextLong(0, 1_000),
        durationSec = r.nextLong(0, 100_000),
        target = randomTarget(r),
        startBatteryC = listOf(null, 10f, 35f).random(r),
        charging = r.nextBoolean(),
        maxThermalLevel = ThermalLevel.entries.random(r),
        secondsToLevel = ThermalLevel.entries.filter { r.nextBoolean() }.associateWith { r.nextLong(-5, 10_000_000_000) },
        batteryCAtSevere = listOf(null, 0f, 31f, 44f, 99f).random(r),
        networks = List(r.nextInt(4)) {
            NetworkOutcome(NetworkKind.entries.random(r), r.nextLong(0, 9_000), r.nextInt(-10, Int.MAX_VALUE))
        },
        sceneId = listOf(null, "a", "b").random(r),
        effects = EffectSettings(smoothing = r.nextFloat(), warmth = r.nextFloat() * 2 - 1),
    )
}
