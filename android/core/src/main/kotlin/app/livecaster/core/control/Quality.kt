package app.livecaster.core.control

import kotlinx.serialization.Serializable

/** 配信の解像度。縦配信では [shortSide] が幅になる。480p の長辺は、符号化器が扱いやすい16の倍数にそろえる。 */
@Serializable
enum class Resolution(val shortSide: Int, val longSide: Int) {
    P480(480, 848),
    P720(720, 1280),
    P1080(1080, 1920),
    P1440(1440, 2560),
}

/** 熱の段階（仕様4章）。 */
@Serializable
enum class ThermalLevel { NORMAL, WARM, HOT, CRITICAL }

/** 美肌に使ってよい処理の上限。利用者の設定より強くはしない。 */
@Serializable
enum class BeautyCap { OFF, LIGHT, FULL }

/** 画面のプレビュー。OFF でも配信の映像は出続ける。 */
@Serializable
enum class PreviewMode { OFF, REDUCED, FULL }

/** 何のために画質を下げているか。画面の知らせと記録に使う。 */
@Serializable
enum class QualityLimit { THERMAL, NETWORK }

/** 利用者が選んだ（または調整が提案した）画質。自動制御は、これより上げない。 */
@Serializable
data class QualityTarget(
    val resolution: Resolution = Resolution.P1080,
    val fps: Int = 30,
    val videoBitrateKbps: Int = 6_000,
) {
    init {
        require(fps in QualityConfig.FLOOR_FPS..60)
        require(videoBitrateKbps > 0)
    }
}

/**
 * 熱の段階の境目。上がる側の値で、下がる側は [hysteresisC]・[hysteresisHeadroom] だけ低い。
 * **値はどれも仮。実機の測定（A56）で決め直す。** 端末ごとの調整（仕様5章）はここを差し替える。
 */
@Serializable
data class ThermalThresholds(
    val warmBatteryC: Float = 39f,
    val hotBatteryC: Float = 42f,
    val criticalBatteryC: Float = 45f,
    val hysteresisC: Float = 1.5f,
    /**
     * OS の熱の予測値。公式の目安に合わせる（0.95 が MODERATE、1.0 が SEVERE）。OS の段が NONE のあいだは使わない。
     * 1.0 を超えた先はどの段に当たるか決まっていないので、予測だけでは CRITICAL にしない。
     */
    val warmHeadroom: Float = 0.95f,
    val hotHeadroom: Float = 1.0f,
    val hysteresisHeadroom: Float = 0.1f,
) {
    init {
        require(warmBatteryC < hotBatteryC && hotBatteryC < criticalBatteryC)
        require(warmHeadroom < hotHeadroom)
        require(hysteresisC > 0 && hysteresisHeadroom > 0)
    }
}

/** 自動制御の設定。配信の開始時に決め、途中では変えない。 */
@Serializable
data class QualityConfig(
    val target: QualityTarget = QualityTarget(),
    /** 回線の実績から決めた、最初のビットレート。[target] を超えない。 */
    val startBitrateKbps: Int = target.videoBitrateKbps,
    /** ここまで下げても送信待ちが減らなければ、コマ数を落とす。 */
    val minBitrateKbps: Int = 1_000,
    /** 端末に負荷が無いときの、ウィジェットの更新頻度。 */
    val widgetFps: Int = 15,
    val thermal: ThermalThresholds = ThermalThresholds(),
    /** 1段戻すのに要る、安定の続いた時間。 */
    val recoveryStableMs: Long = 60_000,
) {
    init {
        require(minBitrateKbps in 1..target.videoBitrateKbps)
        require(startBitrateKbps in minBitrateKbps..target.videoBitrateKbps)
        require(widgetFps in 1..MAX_WIDGET_FPS)
        require(recoveryStableMs >= 60_000) { "回復は安定が60秒続いてから（仕様4章）" }
    }

    companion object {
        /** コマ数の下限（仕様4章）。 */
        const val FLOOR_FPS = 15
        const val MAX_WIDGET_FPS = 15
    }
}

/**
 * いま使ってよい画質。LiveEngine の `applyQuality` にそのまま渡す。
 *
 * [resolution] が変わると符号化器の作り直しになる。それ以外は配信を止めずに変えられる。
 */
@Serializable
data class QualityState(
    val thermalLevel: ThermalLevel,
    val resolution: Resolution,
    val fps: Int,
    val videoBitrateKbps: Int,
    /** 0 なら最後の絵のまま止める（消さない）。 */
    val widgetFps: Int,
    val beauty: BeautyCap,
    val preview: PreviewMode,
    /** 何も下げていなければ空。 */
    val limits: Set<QualityLimit> = emptySet(),
)
