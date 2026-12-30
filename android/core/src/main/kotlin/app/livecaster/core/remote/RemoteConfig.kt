package app.livecaster.core.remote

import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.ThermalThresholds
import app.livecaster.core.youtube.DailyQuotaLedger
import kotlinx.serialization.Serializable

/**
 * 遠隔から止められる機能（F-16）。止めても配信そのものは続けられるものだけを並べる
 * （送信・カメラ・自動制御を止める口は作らない）。
 */
@Serializable
enum class Feature {
    DUAL_CAMERA,
    BEAUTY,
    WIDGET,
    BGM,
    RECORDING,
    CHAT,
    CHAT_MODERATION,
    BROADCAST_API,
    PERSONALIZATION,

    /** H.265 で送る。切ると H.264。 */
    HEVC,
    EXTERNAL_CAMERA,
    SCREEN_SHARE,
    CAPTIONS,

    /** 別の端末からの操作。 */
    COMPANION,

    /** 動画の貼付・再生リスト・オープニング。 */
    PLAYLIST,

    /** GIF・文字の動き・感情の効果。 */
    MOTION,
    COMMENT_OVERLAY,
    NOISE_REDUCTION,

    /** 30秒・60秒の遅延。 */
    STREAM_DELAY,

    /** 配信中の広告の操作。 */
    ADS,

    /** ログイン無しで、動画の URL からコメントを読む。 */
    PUBLIC_CHAT,

    /** 映像の上に描く線。 */
    DRAWING,
    QR,

    /** ピント・明るさ・ISO・シャッター・色を手で決める。止めると、全部自動。 */
    MANUAL_CAMERA,

    /** 1080p・30コマより上。止めると、そこまでに収める。 */
    HIGH_QUALITY,

    /** 端末のマイクの代わりに使うマイク。止めると、端末のマイク。 */
    EXTERNAL_MIC,
}

@Serializable
enum class Platform { ANDROID, IOS }

/** 止めるかどうかを決めるための、この端末の情報。 */
@Serializable
data class RemoteContext(
    val platform: Platform,
    /** 例 `1.4.0`。 */
    val appVersion: String,
    /** 例 `SM-A566B`・`iPhone12,3`。 */
    val deviceModel: String,
    /** Android は API の番号、iOS は版の頭の数。 */
    val osMajor: Int,
)

/**
 * 遠隔の設定を読んだ結果。**配信を始める前に1回だけ**作り、配信中は変えない（途中で画質や機能が勝手に変わるのを防ぐ）。
 */
@Serializable
data class RemoteDecision(
    /** この設定の名前。記録に残し、どの設定で起きたことかを後から引く。設定が無ければ null。 */
    val revision: String? = null,
    val disabled: Set<Feature> = emptySet(),
    val thermal: ThermalThresholds = ThermalThresholds(),
    /** ウィジェットの更新頻度の上限。 */
    val widgetFps: Int = QualityConfig.MAX_WIDGET_FPS,
    /** この1台が1日に使ってよい YouTube の割り当て（単位）。 */
    val quotaPerDevice: Int = DailyQuotaLedger.DEFAULT_DAILY_LIMIT,
    /** 範囲の外などで捨てた項目の名前。記録に残して、設定の間違いに気付けるようにする。 */
    val ignored: List<String> = emptyList(),
) {
    fun allows(feature: Feature): Boolean = feature !in disabled
}
