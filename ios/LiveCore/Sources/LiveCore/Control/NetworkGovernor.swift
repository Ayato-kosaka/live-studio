/// 回線に合わせてビットレートとコマ数を決める。計算は整数だけで行う（両 OS で端数まで同じにするため）。
///
/// - 詰まり: 送信待ちが `highQueueMs` 以上で減っていかない、または映像を捨てた
/// - 詰まったら、実際に送れた量の8割まで下げる。1回で下げるのは2割〜半分（1秒だけの途切れで下限まで落とさないため）。
///   効き目が送信待ちに出るまで `cutIntervalMs` は次を下げない
/// - 下限でも詰まったままなら、`fpsCutAfterMs` ごとにコマ数を 30→24→15 と落とす
/// - 戻すのは、送信待ちが `lowQueueMs` 以下のまま60秒たってから1段だけ。コマ数を先に、次にビットレートを1.5倍ずつ。
///   余力は測れず上げてみるしかないので、上げてすぐ詰まったら次までの待ちを延ばす（`RecoveryWait`）
/// - 切れているあいだは何も変えない。送れた量が 0 でも、回線の細さを表していないため。
///   つながった直後の `graceMs` も、溜まっていた分を送っているだけなので詰まりとみなさない
struct NetworkGovernor {
    /// 上げすぎなら、詰まりはすぐ出る。それより後の詰まりは、場所が変わったなど別の理由とみなす。
    static let relapseWindowMs: Int64 = 120_000
    static let highQueueMs: Int64 = 800
    static let lowQueueMs: Int64 = 300

    /// 1回の入力（1秒）でこれだけ減っていれば、すでにさばけ始めているとみなす。
    static let drainMs: Int64 = 200
    static let cutIntervalMs: Int64 = 2_000
    static let fpsCutAfterMs: Int64 = 5_000
    static let graceMs: Int64 = 3_000
    static let maxGapMs: Int64 = 5_000

    private static let fpsSteps = [QualityConfig.floorFps, 24, 30]

    private(set) var bitrateKbps: Int
    private(set) var fps: Int

    private let config: QualityConfig
    private var connected = false
    private var graceUntilMs: Int64 = 0
    private var lastInputAtMs: Int64?
    private var lastQueuedMs: Int64 = 0
    private var lastDropped: Int64 = 0
    private var lastCutAtMs: Int64?
    private var stableSince: Int64?
    private var wait: RecoveryWait

    init(config: QualityConfig) {
        self.config = config
        bitrateKbps = config.startBitrateKbps
        fps = config.target.fps
        wait = RecoveryWait(baseMs: config.recoveryStableMs, relapseWindowMs: Self.relapseWindowMs)
    }

    /// `thermalKbps`・`thermalFps` は、いま熱が許している上限。実際に使っている画質から下げ、使っていない余力は上げない。
    mutating func accept(_ input: NetworkInput, at atMs: Int64, thermalKbps: Int, thermalFps: Int) {
        let last = lastInputAtMs
        lastInputAtMs = atMs
        // 累計が戻ったら、送信を始め直した印。
        let dropped = input.droppedVideoFrames > lastDropped
        lastDropped = input.droppedVideoFrames
        let draining = lastQueuedMs &- input.queuedMs >= Self.drainMs
        lastQueuedMs = input.queuedMs

        guard input.connected else {
            connected = false
            stableSince = nil
            return
        }
        if !connected {
            connected = true
            graceUntilMs = atMs + Self.graceMs
        }
        if atMs < graceUntilMs {
            stableSince = nil
            return
        }
        // 測れていない間を「安定」に数えない。
        if let last, atMs &- last > Self.maxGapMs { stableSince = nil }

        if dropped || (input.queuedMs >= Self.highQueueMs && !draining) {
            stableSince = nil
            cut(at: atMs, sentKbps: input.sentKbps, thermalKbps: thermalKbps, thermalFps: thermalFps)
        } else if input.queuedMs <= Self.lowQueueMs {
            let since = stableSince ?? atMs
            stableSince = since
            if atMs &- since >= wait.currentMs(at: atMs) {
                stableSince = atMs
                raise(at: atMs, thermalKbps: thermalKbps, thermalFps: thermalFps)
            }
        } else {
            stableSince = nil
        }
    }

    private mutating func cut(at atMs: Int64, sentKbps: Int, thermalKbps: Int, thermalFps: Int) {
        let sinceCut = lastCutAtMs.map { atMs &- $0 } ?? .max
        let using = min(bitrateKbps, thermalKbps)
        if using > config.minBitrateKbps {
            if sinceCut < Self.cutIntervalMs { return }
            // 上限（送れた量の8割）が桁あふれしないよう、先に使っている量で頭を打つ。
            let fitting = min(max(min(max(sentKbps, 0), using) * 4 / 5, using / 2), using * 4 / 5)
            bitrateKbps = max(fitting, config.minBitrateKbps)
        } else {
            bitrateKbps = config.minBitrateKbps
            if sinceCut < Self.fpsCutAfterMs { return }
            guard let lower = Self.fpsSteps.last(where: { $0 < min(fps, thermalFps) }) else { return }
            fps = lower
        }
        lastCutAtMs = atMs
        wait.onWorse(at: atMs)
    }

    private mutating func raise(at atMs: Int64, thermalKbps: Int, thermalFps: Int) {
        let target = config.target
        // 熱が止めている方は、上げても試したことにならない。もう片方を上げる。
        if fps < target.fps && fps < thermalFps {
            fps = min(Self.fpsSteps.first { $0 > fps } ?? target.fps, target.fps)
        } else if bitrateKbps < target.videoBitrateKbps && bitrateKbps < thermalKbps {
            bitrateKbps = min(bitrateKbps * 3 / 2, target.videoBitrateKbps)
        } else {
            return
        }
        wait.onRecovered(at: atMs)
    }
}
