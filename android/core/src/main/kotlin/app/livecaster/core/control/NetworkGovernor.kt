package app.livecaster.core.control

/**
 * 回線に合わせてビットレートとコマ数を決める。計算は整数だけで行う（両 OS で端数まで同じにするため）。
 *
 * - 詰まり: 送信待ちが [HIGH_QUEUE_MS] 以上で減っていかない、または映像を捨てた
 * - 詰まったら、実際に送れた量の8割まで下げる。1回で下げるのは2割〜半分（1秒だけの途切れで下限まで落とさないため）。
 *   効き目が送信待ちに出るまで [CUT_INTERVAL_MS] は次を下げない
 * - 下限でも詰まったままなら、[FPS_CUT_AFTER_MS] ごとにコマ数を 30→24→15 と落とす
 * - 戻すのは、送信待ちが [LOW_QUEUE_MS] 以下のまま60秒たってから1段だけ。コマ数を先に、次にビットレートを1.5倍ずつ。
 *   余力は測れず上げてみるしかないので、上げてすぐ詰まったら次までの待ちを延ばす（[RecoveryWait]）
 * - 切れているあいだは何も変えない。送れた量が 0 でも、回線の細さを表していないため。
 *   つながった直後の [GRACE_MS] も、溜まっていた分を送っているだけなので詰まりとみなさない
 */
internal class NetworkGovernor(private val config: QualityConfig) {
    var bitrateKbps = config.startBitrateKbps
        private set
    var fps = config.target.fps
        private set

    private var connected = false
    private var graceUntilMs = 0L
    private var lastInputAtMs: Long? = null
    private var lastQueuedMs = 0L
    private var lastDropped = 0L
    private var lastCutAtMs: Long? = null
    private var stableSince: Long? = null
    private val wait = RecoveryWait(config.recoveryStableMs, RELAPSE_WINDOW_MS)

    /** [thermalKbps]・[thermalFps] は、いま熱が許している上限。実際に使っている画質から下げ、使っていない余力は上げない。 */
    fun accept(input: NetworkInput, thermalKbps: Int, thermalFps: Int) {
        val at = input.atMs
        val last = lastInputAtMs
        lastInputAtMs = at
        // 累計が戻ったら、送信を始め直した印。
        val dropped = input.droppedVideoFrames > lastDropped
        lastDropped = input.droppedVideoFrames
        val draining = lastQueuedMs - input.queuedMs >= DRAIN_MS
        lastQueuedMs = input.queuedMs

        if (!input.connected) {
            connected = false
            stableSince = null
            return
        }
        if (!connected) {
            connected = true
            graceUntilMs = at + GRACE_MS
        }
        if (at < graceUntilMs) {
            stableSince = null
            return
        }
        // 測れていない間を「安定」に数えない。
        if (last != null && at - last > MAX_GAP_MS) stableSince = null

        if (dropped || (input.queuedMs >= HIGH_QUEUE_MS && !draining)) {
            stableSince = null
            cut(at, input.sentKbps, thermalKbps, thermalFps)
        } else if (input.queuedMs <= LOW_QUEUE_MS) {
            val since = stableSince ?: at.also { stableSince = it }
            if (at - since >= wait.currentMs(at)) {
                stableSince = at
                raise(at, thermalKbps, thermalFps)
            }
        } else {
            stableSince = null
        }
    }

    private fun cut(atMs: Long, sentKbps: Int, thermalKbps: Int, thermalFps: Int) {
        val sinceCut = lastCutAtMs?.let { atMs - it } ?: Long.MAX_VALUE
        val using = minOf(bitrateKbps, thermalKbps)
        if (using > config.minBitrateKbps) {
            if (sinceCut < CUT_INTERVAL_MS) return
            val fitting = (sentKbps.toLong() * 4 / 5).coerceIn(using.toLong() / 2, using.toLong() * 4 / 5).toInt()
            bitrateKbps = maxOf(fitting, config.minBitrateKbps)
        } else {
            bitrateKbps = config.minBitrateKbps
            if (sinceCut < FPS_CUT_AFTER_MS) return
            val lower = FPS_STEPS.lastOrNull { it < minOf(fps, thermalFps) } ?: return
            fps = lower
        }
        lastCutAtMs = atMs
        wait.onWorse(atMs)
    }

    private fun raise(atMs: Long, thermalKbps: Int, thermalFps: Int) {
        val target = config.target
        // 熱が止めている方は、上げても試したことにならない。もう片方を上げる。
        if (fps < target.fps && fps < thermalFps) {
            fps = minOf(FPS_STEPS.firstOrNull { it > fps } ?: target.fps, target.fps)
        } else if (bitrateKbps < target.videoBitrateKbps && bitrateKbps < thermalKbps) {
            bitrateKbps = minOf(bitrateKbps.toLong() * 3 / 2, target.videoBitrateKbps.toLong()).toInt()
        } else {
            return
        }
        wait.onRecovered(atMs)
    }

    companion object {
        /** 上げすぎなら、詰まりはすぐ出る。それより後の詰まりは、場所が変わったなど別の理由とみなす。 */
        const val RELAPSE_WINDOW_MS = 120_000L
        const val HIGH_QUEUE_MS = 800L
        const val LOW_QUEUE_MS = 300L

        /** 1回の入力（1秒）でこれだけ減っていれば、すでにさばけ始めているとみなす。 */
        const val DRAIN_MS = 200L
        const val CUT_INTERVAL_MS = 2_000L
        const val FPS_CUT_AFTER_MS = 5_000L
        const val GRACE_MS = 3_000L
        const val MAX_GAP_MS = 5_000L

        private val FPS_STEPS = listOf(QualityConfig.FLOOR_FPS, 24, 30)
    }
}
