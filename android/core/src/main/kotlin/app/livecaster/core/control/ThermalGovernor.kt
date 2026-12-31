package app.livecaster.core.control

/**
 * 熱で落とす段。下へ行くほど強く落とす。前の段で落としたものは、次の段でも落としたまま。
 *
 * 同じ [level] の2つ目（`…_LONG`）は、その熱さが [ThermalGovernor.ESCALATE_AFTER_MS] 続いたときに使う。
 * 視聴者に見えにくいもの（ウィジェットの更新・美肌・手元のプレビュー）から先に落とすため、映像の変化は HOT から。
 * 1440p は描く画素が 1080p の約1.8倍あるので、HOT に入ったところで 1080p に落とす。
 */
internal enum class ThermalStep(
    val level: ThermalLevel,
    val widgetFps: Int,
    val beauty: BeautyCap,
    val preview: PreviewMode,
    val fps: Int,
    val resolution: Resolution,
) {
    NORMAL(ThermalLevel.NORMAL, QualityConfig.MAX_WIDGET_FPS, BeautyCap.FULL, PreviewMode.FULL, 60, Resolution.P1440),
    WARM(ThermalLevel.WARM, 5, BeautyCap.FULL, PreviewMode.FULL, 60, Resolution.P1440),
    WARM_LONG(ThermalLevel.WARM, 5, BeautyCap.LIGHT, PreviewMode.FULL, 60, Resolution.P1440),
    HOT(ThermalLevel.HOT, 2, BeautyCap.OFF, PreviewMode.REDUCED, 24, Resolution.P1080),
    HOT_LONG(ThermalLevel.HOT, 2, BeautyCap.OFF, PreviewMode.REDUCED, 24, Resolution.P720),

    // 投げ銭の通知が出ないままにならないよう、ウィジェットは毎秒1回だけ残す。
    CRITICAL(ThermalLevel.CRITICAL, 1, BeautyCap.OFF, PreviewMode.OFF, QualityConfig.FLOOR_FPS, Resolution.P480),
    ;

    companion object {
        fun firstOf(level: ThermalLevel) = entries.first { it.level == level }

        fun lastOf(level: ThermalLevel) = entries.last { it.level == level }
    }
}

/**
 * 熱の段を決める。入力は4つ（OS の段・熱の予測・電池の温度・カメラの圧力）で、**いちばん悪いもの**に合わせる
 * （OS の段が NONE のまま動かない機種があるため、1つの値を信じきらない）。
 *
 * - 上がるのは、境目に届いたその入力ですぐ。何段でも一度に上がる
 * - 下がるのは、全部の値が「いまの段の境目 − 差」を割ったまま60秒たってから、1段だけ。次の段もまた60秒待つ
 * - 戻してすぐ（[RELAPSE_WINDOW_MS] のうちに）また熱くなったら、次に戻すまでの待ちを倍にする。最大8倍。
 *   戻しては落とすのをくり返すと、解像度が変わるたびに視聴者の画が乱れるため
 * - 値が1つも取れなくなったら、いまの段を保つ。冷えたとは言えないので、戻しも上げもしない
 * - 端末が冷えているのに熱の予測だけが高ければ、その予測は使い物にならない機種とみなし、配信が終わるまで使わない。
 *   Android 16 の模擬端末は、電池 25℃・OS の段 NONE のまま高い予測を返しつづけ、始めた直後に顔の補正まで切れた
 */
internal class ThermalGovernor(private val config: QualityConfig) {
    var step = ThermalStep.NORMAL
        private set

    private val status = Reading<ThermalStatus>()
    private val camera = Reading<ThermalStatus>()
    private val headroom = Reading<Float>()
    private val batteryC = Reading<Float>()

    /** 熱の予測が、この端末では当てにならないと分かった。 */
    private var headroomDistrusted = false

    /** いまの段を下がってよい状態が、いつから続いているか。 */
    private var coolSince: Long? = null

    /** いまの段の熱さが、いつから続いているか。 */
    private var hotSince: Long? = null
    private val wait = RecoveryWait(config.recoveryStableMs, RELAPSE_WINDOW_MS)

    fun accept(input: ThermalInput) {
        status.update(input.status, input.atMs)
        camera.update(input.cameraStatus, input.atMs)
        headroom.update(input.headroom?.takeIf { it.isFinite() && it >= 0f }, input.atMs)
        batteryC.update(input.batteryC?.takeIf { it in PLAUSIBLE_BATTERY_C }, input.atMs)
        if (isCool() && (headroom.value ?: 0f) >= config.thermal.warmHeadroom) headroomDistrusted = true
        advance(input.atMs)
    }

    /** 時刻だけを進める。最後に測った値が続いているとみなす。 */
    fun advance(atMs: Long) {
        val level = step.level
        val demand = demand(margin = false)
        val held = demand(margin = true)
        if (demand == null || held == null) {
            coolSince = null
            hotSince = null
            return
        }
        when {
            demand.level > level -> {
                step = ThermalStep.firstOf(demand.level)
                coolSince = null
                hotSince = atMs.takeIf { demand.sustained }
                wait.onWorse(atMs)
            }
            held.level >= level -> {
                coolSince = null
                if (demand.level < level || !demand.sustained) {
                    hotSince = null
                } else {
                    val since = hotSince ?: atMs.also { hotSince = it }
                    if (atMs - since >= ESCALATE_AFTER_MS) step = ThermalStep.lastOf(level)
                }
            }
            else -> {
                hotSince = null
                val since = coolSince ?: atMs.also { coolSince = it }
                if (atMs - since >= wait.currentMs(atMs)) {
                    val lower = ThermalLevel.entries[level.ordinal - 1]
                    // 戻した先でも「長く続いた」方から入る。冷えたばかりで一気に負荷を戻さないため。
                    step = ThermalStep.lastOf(lower)
                    coolSince = atMs.takeIf { held.level < lower }
                    wait.onRecovered(atMs)
                }
            }
        }
    }

    /** 予測のほかの値が、そろって冷えていると言っているか。電池の温度が取れないときは、確かめようがないので false。 */
    private fun isCool(): Boolean {
        val battery = batteryC.value ?: return false
        return battery < COOL_BATTERY_C && listOf(status, camera).all { (it.value ?: ThermalStatus.NONE) == ThermalStatus.NONE }
    }

    /** [sustained] は、この熱さが続いたら同じ段の中でもう一段落とすべきか。 */
    private class Demand(val level: ThermalLevel, val sustained: Boolean)

    /** 値が1つも無ければ null。[margin] なら、境目を差の分だけ下げて見る（戻してよいかの判断用）。 */
    private fun demand(margin: Boolean): Demand? {
        val t = config.thermal
        val c = if (margin) t.hysteresisC else 0f
        val h = if (margin) t.hysteresisHeadroom else 0f
        val all = listOfNotNull(
            status.value?.let(::fromStatus),
            camera.value?.let(::fromStatus),
            batteryC.value?.let {
                fromNumber(it, t.warmBatteryC - c, t.hotBatteryC - c, t.criticalBatteryC - c)
            },
            headroom.value?.takeUnless { headroomDistrusted }?.let {
                fromNumber(it, t.warmHeadroom - h, t.hotHeadroom - h, critical = Float.POSITIVE_INFINITY)
            },
        )
        val worst = all.maxOfOrNull { it.level } ?: return null
        return Demand(worst, all.any { it.level == worst && it.sustained })
    }

    /** iOS の fair（LIGHT）は撮影中はほとんどいつも出るので、続いても美肌までは落とさない。 */
    private fun fromStatus(status: ThermalStatus): Demand = when (status) {
        ThermalStatus.NONE -> Demand(ThermalLevel.NORMAL, false)
        ThermalStatus.LIGHT -> Demand(ThermalLevel.WARM, false)
        ThermalStatus.MODERATE -> Demand(ThermalLevel.WARM, true)
        ThermalStatus.SEVERE -> Demand(ThermalLevel.HOT, true)
        ThermalStatus.CRITICAL, ThermalStatus.EMERGENCY, ThermalStatus.SHUTDOWN -> Demand(ThermalLevel.CRITICAL, true)
    }

    private fun fromNumber(value: Float, warm: Float, hot: Float, critical: Float): Demand = when {
        value >= critical -> Demand(ThermalLevel.CRITICAL, true)
        value >= hot -> Demand(ThermalLevel.HOT, true)
        value >= warm -> Demand(ThermalLevel.WARM, true)
        else -> Demand(ThermalLevel.NORMAL, false)
    }

    /** センサー1つぶんの最後の値。少しのあいだ取れなくても使い続け、[STALE_AFTER_MS] を過ぎたら無いものとして扱う。 */
    private class Reading<T : Any> {
        var value: T? = null
            private set
        private var measuredAtMs = 0L

        fun update(new: T?, atMs: Long) {
            if (new != null) {
                value = new
                measuredAtMs = atMs
            } else if (atMs - measuredAtMs > STALE_AFTER_MS) {
                value = null
            }
        }
    }

    companion object {
        /** 負荷を戻してから温度に出るまで何分もかかるので、長めに見る。 */
        const val RELAPSE_WINDOW_MS = 600_000L

        /** 同じ段の熱さがこれだけ続いたら、段の中でもう一段落とす。 */
        const val ESCALATE_AFTER_MS = 60_000L

        /** 測り直しても値が返らないとき、最後の値を信じる長さ。 */
        const val STALE_AFTER_MS = 60_000L

        /** 電池がこれより冷たければ、本体が OS の境目まで熱いことはまず無い。 */
        const val COOL_BATTERY_C = 35f

        /** この外はセンサーの誤りとみなし、値が無いものとして扱う。 */
        val PLAUSIBLE_BATTERY_C = -30f..90f
    }
}
