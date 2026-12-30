package app.livecaster.core.profile

import app.livecaster.core.control.QualityConfig
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.ThermalLevel
import app.livecaster.core.scene.EffectSettings
import kotlinx.serialization.Serializable

@Serializable
enum class NetworkKind { WIFI, CELLULAR, OTHER }

/** 配信1回ぶんの、学ぶ材料。場所・Wi-Fi の名前・コメントは入れない。 */
@Serializable
data class SessionOutcome(
    val startedAtEpochMs: Long,
    val durationSec: Long,
    /** 始めたときの画質。 */
    val target: QualityTarget,
    val startBatteryC: Float? = null,
    val maxBatteryC: Float? = null,
    val charging: Boolean = false,
    val maxThermalLevel: ThermalLevel = ThermalLevel.NORMAL,
    /** 始めてから各段に初めて届くまでの秒。届かなかった段は入れない。 */
    val secondsToLevel: Map<ThermalLevel, Long> = emptyMap(),
    /** OS の熱の状態が SEVERE に届いたときの電池の温度。落とし始めの温度を早めるのに使う。 */
    val batteryCAtSevere: Float? = null,
    /** 使った回線ごとの実績。 */
    val networks: List<NetworkOutcome> = emptyList(),
    val sceneId: String? = null,
    val effects: EffectSettings = EffectSettings(),
)

@Serializable
data class NetworkOutcome(
    val kind: NetworkKind,
    val seconds: Long,
    /** 送信待ちが増えずに送れたビットレートの、低い方から10%の値。 */
    val sustainedKbps: Int,
)

/** 端末の中だけに持つ学習の結果（F-13・仕様5章）。外へ送らない。 */
@Serializable
data class StreamProfile(
    val version: Int = VERSION,
    /** 切ると [Personalizer.suggest] は利用者の設定をそのまま返す。学ぶのも止める。 */
    val enabled: Boolean = true,
    /** 新しい順。[MAX_OUTCOMES] 件まで。 */
    val outcomes: List<SessionOutcome> = emptyList(),
) {
    companion object {
        const val VERSION = 1
        const val MAX_OUTCOMES = 50
    }
}

/** 配信を始める直前の状況。 */
@Serializable
data class StartContext(
    val network: NetworkKind,
    val batteryC: Float? = null,
    val charging: Boolean = false,
    /** 利用者が設定で選んだ画質。提案はこれを超えない。 */
    val userTarget: QualityTarget = QualityTarget(),
)

@Serializable
enum class SuggestionReason { HEAT_HISTORY, NETWORK_HISTORY, USAGE }

/** 次の配信の初期値。 */
@Serializable
data class StartSuggestion(
    val config: QualityConfig,
    /** よく使う場面・効果。履歴が足りなければ null。 */
    val sceneId: String? = null,
    val effects: EffectSettings? = null,
    /** 利用者の設定から変えた理由。変えていなければ空。 */
    val reasons: Set<SuggestionReason> = emptySet(),
)

/** 使う人に合わせた調整。純粋な計算で、同じ入力に同じ結果を返す（両 OS で `testdata/profile/` の同じ JSON を通す）。 */
interface Personalizer {
    /** 履歴が無い・調整が切られているときは、利用者の設定のままを返す。 */
    fun suggest(profile: StreamProfile, context: StartContext): StartSuggestion

    /** 配信1回ぶんを学んだ新しい結果を返す。短すぎる配信（例: 試し撮り）は学ばない。 */
    fun learn(profile: StreamProfile, outcome: SessionOutcome): StreamProfile
}

/** 学習の結果の置き場。壊れていて読めないときは、初期状態を返して作り直す（配信を始められなくしない）。 */
interface ProfileStore {
    suspend fun load(): StreamProfile

    /** 途中で落ちても前の内容が残るように、別のファイルに書いてから置き換える。 */
    suspend fun save(profile: StreamProfile)

    /** 初期化。履歴を消し、[StreamProfile.enabled] は残す。 */
    suspend fun reset()
}
