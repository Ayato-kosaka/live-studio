package app.livecaster.core.profile

import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.control.ThermalThresholds
import app.livecaster.core.scene.EffectSettings
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * [Personalizer] の実装。
 *
 * どの値も「実績＋**既定値どおりだった仮の2回**」の中央値で決める。履歴が1回なら必ず既定のまま、2回で半分だけ寄り、
 * 3回そろって初めて実績が主になる。中央値なので、異常な1回は値の大きさに関わらず結果をほとんど動かさない。
 * 使うのは新しい [RECENT] 回まで。古い季節・前の住まいの回線は忘れる。
 *
 * @param thresholds 熱の境目の既定値。@param widgetFps ウィジェットの更新頻度の上限。どちらも遠隔の設定（`RemoteDecision`）から渡す
 */
class DefaultPersonalizer(
    private val thresholds: ThermalThresholds = ThermalThresholds(),
    private val widgetFps: Int = QualityConfig.MAX_WIDGET_FPS,
) : Personalizer {

    override fun suggest(profile: StreamProfile, context: StartContext): StartSuggestion {
        val user = context.userTarget
        if (!profile.enabled || profile.outcomes.isEmpty()) {
            return StartSuggestion(config(user, user.videoBitrateKbps, thresholds))
        }
        val outcomes = profile.outcomes.sortedByDescending { it.startedAtEpochMs }
        val target = targetFor(outcomes, context)
        val learned = thresholdsFor(outcomes)
        val start = startKbps(outcomes, context.network, target)
        val usual = outcomes.take(RECENT).takeIf { it.size >= MIN_USAGE }
        val sceneId = usual?.let(::usualScene)
        val effects = usual?.let(::usualEffects)
        val config = config(target, start, learned)
        return StartSuggestion(
            config = config,
            sceneId = sceneId,
            effects = effects,
            reasons = buildSet {
                if (target != user || learned != thresholds) add(SuggestionReason.HEAT_HISTORY)
                if (config.startBitrateKbps < target.videoBitrateKbps) add(SuggestionReason.NETWORK_HISTORY)
                if (sceneId != null || effects?.isNeutral == false) add(SuggestionReason.USAGE)
            },
        )
    }

    override fun learn(profile: StreamProfile, outcome: SessionOutcome): StreamProfile {
        if (!profile.enabled || outcome.durationSec < MIN_LEARN_SEC) return profile
        // 同じ配信を2度渡されても（まとめ画面の開き直しなど）、1回ぶんとして数える。
        val others = profile.outcomes.filter { it.startedAtEpochMs != outcome.startedAtEpochMs }
        return profile.copy(
            outcomes = (others + outcome).sortedByDescending { it.startedAtEpochMs }.take(StreamProfile.MAX_OUTCOMES),
        )
    }

    private fun config(target: QualityTarget, startKbps: Int, thermal: ThermalThresholds): QualityConfig {
        val min = minOf(MIN_KBPS, target.videoBitrateKbps)
        return QualityConfig(
            target = target,
            startBitrateKbps = startKbps.coerceIn(min, target.videoBitrateKbps),
            minBitrateKbps = min,
            widgetFps = widgetFps,
            thermal = thermal,
        )
    }

    /**
     * 選んだ解像度で始めると30分もたずに HOT になる端末・季節なら、最初から1段下げる（途中で画が切り替わるのを避ける）。
     * 1440p は、1080p でももたなければ 720p まで下げる。
     *
     * 720p より下からは始めない。それでも熱ければ自動制御が落とす。720p の回ばかりになると 1080p の実績が
     * 直近 [RECENT] 回から抜けていくので、しばらくすると 1080p を試し直す（下げたままにならない）。
     */
    private fun targetFor(outcomes: List<SessionOutcome>, context: StartContext): QualityTarget {
        val alike = outcomes.filter { it.isLike(context) }.take(RECENT)
        var target = context.userTarget
        while (true) {
            val lighter = lighter(target) ?: return target
            val seconds = alike.mapNotNull { secondsUntilHot(it, target.resolution) }
            if (medianWithPrior(seconds, NEVER_HOT_SEC) >= ENOUGH_COOL_SEC) return target
            target = lighter
        }
    }

    private fun lighter(target: QualityTarget): QualityTarget? {
        val (resolution, enoughKbps) = when (target.resolution) {
            Resolution.P1440 -> Resolution.P1080 to KBPS_FOR_1080P
            Resolution.P1080 -> Resolution.P720 to KBPS_FOR_720P
            Resolution.P720, Resolution.P480 -> return null
        }
        return QualityTarget(resolution, minOf(target.fps, 30), minOf(target.videoBitrateKbps, enoughKbps))
    }

    /** 充電の有無と、始めたときの電池の温度が近い回だけを比べる（冬の実績で夏を決めないため）。 */
    private fun SessionOutcome.isLike(context: StartContext): Boolean {
        val then = startBatteryC
        val now = context.batteryC
        return charging == context.charging && (then == null || now == null || abs(then - now) <= SIMILAR_START_C)
    }

    /** [resolution] で始めたら HOT まで何秒もつか、の証拠。その回から何も言えなければ null。 */
    private fun secondsUntilHot(outcome: SessionOutcome, resolution: Resolution): Int? {
        val reached = outcome.secondsToLevel.filterKeys { it >= ThermalLevel.HOT }.values.minOrNull()
            ?: outcome.durationSec.takeIf { outcome.maxThermalLevel >= ThermalLevel.HOT }
        return when {
            // 軽い画質で熱くなったなら、重い画質ならもっと早い。逆に、軽い画質で熱くならなくても何も言えない。
            reached != null -> reached.coerceIn(0, NEVER_HOT_SEC.toLong()).toInt().takeIf { outcome.target.resolution <= resolution }
            outcome.target.resolution < resolution || outcome.durationSec < ENOUGH_COOL_SEC -> null
            else -> NEVER_HOT_SEC
        }
    }

    /** OS が SEVERE と言ったときの電池の温度が既定の見込みより低い端末では、境目を全部同じだけ下げる。上げることはしない。 */
    private fun thresholdsFor(outcomes: List<SessionOutcome>): ThermalThresholds {
        val expected = tenths(thresholds.hotBatteryC + HOT_BEFORE_SEVERE_C)
        val severe = outcomes.asSequence()
            .mapNotNull { it.batteryCAtSevere }
            .filter { it in PLAUSIBLE_SEVERE_C }
            .take(RECENT)
            .map { minOf(tenths(it), expected) }
            .toList()
        val shift = (expected - medianWithPrior(severe, expected)).coerceIn(0, MAX_SHIFT_TENTHS)
        if (shift == 0) return thresholds
        val down = shift / 10f
        return thresholds.copy(
            warmBatteryC = thresholds.warmBatteryC - down,
            hotBatteryC = thresholds.hotBatteryC - down,
            criticalBatteryC = thresholds.criticalBatteryC - down,
        )
    }

    private fun startKbps(outcomes: List<SessionOutcome>, kind: NetworkKind, target: QualityTarget): Int {
        val max = target.videoBitrateKbps
        val sent = outcomes.asSequence()
            .mapNotNull { outcome ->
                val seconds = outcome.networks.filter { it.kind == kind && it.sustainedKbps > 0 }
                    .maxByOrNull { it.seconds }
                    ?.takeIf { it.seconds >= MIN_NETWORK_SEC }
                    ?: return@mapNotNull null
                // その回の設定いっぱいまで送れていたなら、回線の限界はまだ見えていない。
                val unlimited = seconds.sustainedKbps.toLong() * 10 >= outcome.target.videoBitrateKbps.toLong() * 9
                if (unlimited) maxOf(seconds.sustainedKbps, max) else seconds.sustainedKbps
            }
            .take(RECENT)
            .map { minOf(it, max) }
            .toList()
        val expected = medianWithPrior(sent, max)
        // 音と通信の付け足しの分、1割の余裕を見る。
        return if (expected >= max) max else expected / 10 * 9
    }

    /** 半分以上の回で使った場面。同じ回数なら新しい方。 */
    private fun usualScene(recent: List<SessionOutcome>): String? {
        val counts = recent.mapNotNull { it.sceneId }.groupingBy { it }.eachCount()
        return counts.maxByOrNull { it.value }?.takeIf { it.value * 2 >= recent.size }?.key
    }

    /** 実際に使った設定のうち、ほかの回といちばん近いもの。平均を取ると、一度も使っていない見た目になるため。 */
    private fun usualEffects(recent: List<SessionOutcome>): EffectSettings =
        recent.map { it.effects }.let { all -> all.minBy { a -> all.sumOf { b -> distance(a, b) } } }

    private fun distance(a: EffectSettings, b: EffectSettings): Int =
        thousandths(a.smoothing, b.smoothing) + thousandths(a.brightness, b.brightness) +
            thousandths(a.contrast, b.contrast) + thousandths(a.saturation, b.saturation) + thousandths(a.warmth, b.warmth) +
            faceValues(a).zip(faceValues(b)).sumOf { (x, y) -> thousandths(x, y) } +
            // 選んだ種類が違えば、つまみを端から端まで動かしたのと同じだけ離れているとみなす。
            listOf(a.makeup.look to b.makeup.look, a.filter?.id to b.filter?.id, a.accessory to b.accessory).count { (x, y) -> x != y } * 1000

    private fun faceValues(e: EffectSettings): List<Float> = with(e.shape) {
        listOf(slim, chin, jaw, cheekbone, forehead, eyeSize, eyeDistance, eyeTilt, noseBridge, noseWing, mouthSize, mouthCorner)
    } + with(e.skin) {
        listOf(brightness, tone, gloss, darkCircle, smileLine, teeth, eyes, contour)
    } + with(e.makeup) {
        // 選んでいないメイクの濃さは、見た目に出ない。
        if (look == null) listOf(0f, 0f, 0f, 0f, 0f, 0f) else listOf(amount, lip, cheek, brow, shadow, liner)
    } + (e.filter?.amount ?: 0f)

    /** 端数は切り捨て（四捨五入は、負の数の .5 の向きが OS の標準ライブラリで違うため）。 */
    private fun thousandths(a: Float, b: Float): Int = abs((a * 1000).toInt() - (b * 1000).toInt())

    private fun tenths(celsius: Float): Int = (celsius * 10).roundToInt()

    companion object {
        /** 見る回数。 */
        const val RECENT = 10

        /** これより短い配信は試し撮りとみなし、学ばない。 */
        const val MIN_LEARN_SEC = 300L

        /** 場面と効果を提案するのに要る回数。 */
        const val MIN_USAGE = 3

        /** 1回の中でこれより短くしか使っていない回線は見ない。 */
        const val MIN_NETWORK_SEC = 120L
        const val PRIOR_COUNT = 2
        const val MIN_KBPS = 1_000
        const val KBPS_FOR_1080P = 6_000
        const val KBPS_FOR_720P = 4_000
        const val ENOUGH_COOL_SEC = 1_800
        const val NEVER_HOT_SEC = 7_200
        const val SIMILAR_START_C = 5f

        /** OS の SEVERE より、これだけ手前で HOT に入りたい。 */
        const val HOT_BEFORE_SEVERE_C = 1f
        const val MAX_SHIFT_TENTHS = 50
        val PLAUSIBLE_SEVERE_C = 30f..60f

        /** [values] に [prior] を [PRIOR_COUNT] 個足した中央値。偶数個なら真ん中2つの平均（端数は切り捨て）。 */
        internal fun medianWithPrior(values: List<Int>, prior: Int): Int {
            val sorted = (values + List(PRIOR_COUNT) { prior }).sorted()
            val middle = sorted.size / 2
            return if (sorted.size % 2 == 1) {
                sorted[middle]
            } else {
                ((sorted[middle - 1].toLong() + sorted[middle]) / 2).toInt()
            }
        }
    }
}
