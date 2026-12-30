package app.livecaster.core.control

/**
 * [QualityController] の実装。熱（[ThermalGovernor]）と回線（[NetworkGovernor]）を別々に決め、欄ごとに低い方を採る。
 *
 * 配信を始める前にいまの熱を1回 [accept] してから [state] で符号化器を作ると、熱い端末で始めた直後の作り直しを避けられる。
 */
class DefaultQualityController(override val config: QualityConfig) : QualityController {
    private val thermal = ThermalGovernor(config)
    private val network = NetworkGovernor(config)
    private var nowMs = Long.MIN_VALUE

    override var state: QualityState = combine()
        private set

    override fun accept(input: ControlInput): QualityState {
        // 時刻が戻った入力でも落とさない（配信を止めない）。戻った分は、時間が進んでいないものとして扱う。
        nowMs = maxOf(nowMs, input.atMs)
        when (input) {
            is ThermalInput -> thermal.accept(input.copy(atMs = nowMs))
            is NetworkInput -> {
                thermal.advance(nowMs)
                val allowed = allowedByHeat()
                network.accept(input.copy(atMs = nowMs), allowed.videoBitrateKbps, allowed.fps)
            }
            is TickInput -> thermal.advance(nowMs)
        }
        val next = combine()
        if (next != state) state = next
        return state
    }

    private fun combine(): QualityState {
        val heat = allowedByHeat()
        val bitrate = minOf(heat.videoBitrateKbps, network.bitrateKbps)
        val fps = minOf(heat.fps, network.fps)
        val target = config.target
        val limits = buildSet {
            if (heat != at(ThermalStep.NORMAL)) add(QualityLimit.THERMAL)
            if (network.bitrateKbps < target.videoBitrateKbps || network.fps < target.fps) add(QualityLimit.NETWORK)
        }
        return QualityState(
            thermalLevel = thermal.step.level,
            resolution = heat.resolution,
            fps = fps,
            videoBitrateKbps = bitrate,
            widgetFps = heat.widgetFps,
            beauty = heat.beauty,
            preview = heat.preview,
            limits = limits,
        )
    }

    private data class Allowed(
        val resolution: Resolution,
        val fps: Int,
        val videoBitrateKbps: Int,
        val widgetFps: Int,
        val beauty: BeautyCap,
        val preview: PreviewMode,
    )

    private fun allowedByHeat() = at(thermal.step)

    private fun at(step: ThermalStep): Allowed {
        val target = config.target
        val resolution = minOf(target.resolution, step.resolution)
        // 解像度を落としたら、その大きさに要らないビットレートも落とす（送信も熱の元）。利用者が選んだ解像度のままなら触らない。
        val enough = if (resolution < target.resolution) {
            maxOf(minOf(target.videoBitrateKbps, sufficientKbps(resolution)), config.minBitrateKbps)
        } else {
            target.videoBitrateKbps
        }
        return Allowed(
            resolution = resolution,
            fps = minOf(target.fps, step.fps),
            videoBitrateKbps = enough,
            widgetFps = minOf(config.widgetFps, step.widgetFps),
            beauty = step.beauty,
            preview = step.preview,
        )
    }

    private fun sufficientKbps(resolution: Resolution): Int = when (resolution) {
        Resolution.P1440 -> Int.MAX_VALUE
        Resolution.P1080 -> 9_000
        Resolution.P720 -> 4_000
        Resolution.P480 -> 1_500
    }
}
