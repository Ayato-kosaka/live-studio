/// 熱で落とす段。下へ行くほど強く落とす。前の段で落としたものは、次の段でも落としたまま。
///
/// 同じ `level` の2つ目（`…Long`）は、その熱さが `ThermalGovernor.escalateAfterMs` 続いたときに使う。
/// 視聴者に見えにくいもの（ウィジェットの更新・美肌・手元のプレビュー）から先に落とすため、映像の変化は hot から。
enum ThermalStep: CaseIterable {
    case normal
    case warm
    case warmLong
    case hot
    case hotLong
    case critical

    var level: ThermalLevel {
        switch self {
        case .normal: .normal
        case .warm, .warmLong: .warm
        case .hot, .hotLong: .hot
        case .critical: .critical
        }
    }

    var widgetFps: Int {
        switch self {
        case .normal: QualityConfig.maxWidgetFps
        case .warm, .warmLong: 5
        case .hot, .hotLong: 2
        // 投げ銭の通知が出ないままにならないよう、毎秒1回だけ残す。
        case .critical: 1
        }
    }

    var beauty: BeautyCap {
        switch self {
        case .normal, .warm: .full
        case .warmLong: .light
        case .hot, .hotLong, .critical: .off
        }
    }

    var preview: PreviewMode {
        switch self {
        case .normal, .warm, .warmLong: .full
        case .hot, .hotLong: .reduced
        case .critical: .off
        }
    }

    var fps: Int {
        switch self {
        case .normal, .warm, .warmLong: 60
        case .hot, .hotLong: 24
        case .critical: QualityConfig.floorFps
        }
    }

    var resolution: Resolution {
        switch self {
        case .normal, .warm, .warmLong: .p1440
        // 1440p は描く画素が 1080p の約1.8倍あるので、hot に入ったところで落とす。
        case .hot: .p1080
        case .hotLong: .p720
        case .critical: .p480
        }
    }

    /// その段階に入ったときの段。
    static func first(of level: ThermalLevel) -> ThermalStep {
        switch level {
        case .normal: .normal
        case .warm: .warm
        case .hot: .hot
        case .critical: .critical
        }
    }

    /// その段階が長く続いたときの段。
    static func last(of level: ThermalLevel) -> ThermalStep {
        switch level {
        case .normal: .normal
        case .warm: .warmLong
        case .hot: .hotLong
        case .critical: .critical
        }
    }
}

/// 熱の段を決める。入力は4つ（OS の段・熱の予測・電池の温度・カメラの圧力）で、**いちばん悪いもの**に合わせる
/// （OS の段が none のまま動かない機種があるため、1つの値を信じきらない）。
///
/// - 上がるのは、境目に届いたその入力ですぐ。何段でも一度に上がる
/// - 下がるのは、全部の値が「いまの段の境目 − 差」を割ったまま60秒たってから、1段だけ。次の段もまた60秒待つ
/// - 戻してすぐ（`relapseWindowMs` のうちに）また熱くなったら、次に戻すまでの待ちを倍にする。最大8倍。
///   戻しては落とすのをくり返すと、解像度が変わるたびに視聴者の画が乱れるため
/// - 値が1つも取れなくなったら、いまの段を保つ。冷えたとは言えないので、戻しも上げもしない
/// - 端末が冷えているのに熱の予測だけが高ければ、その予測は使い物にならない機種とみなし、配信が終わるまで使わない
///   （iOS に予測は無いが、同じ入力で同じ結果になるように Android とそろえる）
struct ThermalGovernor: Sendable {
    /// 負荷を戻してから温度に出るまで何分もかかるので、長めに見る。
    static let relapseWindowMs: Int64 = 600_000

    /// 同じ段の熱さがこれだけ続いたら、段の中でもう一段落とす。
    static let escalateAfterMs: Int64 = 60_000

    /// 測り直しても値が返らないとき、最後の値を信じる長さ。
    static let staleAfterMs: Int64 = 60_000

    /// 電池がこれより冷たければ、本体が OS の境目まで熱いことはまず無い。
    static let coolBatteryC: Float = 35

    /// この外はセンサーの誤りとみなし、値が無いものとして扱う。
    static let plausibleBatteryC: ClosedRange<Float> = -30...90

    private(set) var step = ThermalStep.normal

    private let thresholds: ThermalThresholds
    private var status = Reading<ThermalStatus>()
    private var camera = Reading<ThermalStatus>()
    private var headroom = Reading<Float>()
    private var batteryC = Reading<Float>()

    /// 熱の予測が、この端末では当てにならないと分かった。
    private var headroomDistrusted = false

    /// いまの段を下がってよい状態が、いつから続いているか。
    private var coolSince: Int64?

    /// いまの段の熱さが、いつから続いているか。
    private var hotSince: Int64?
    private var wait: RecoveryWait

    init(config: QualityConfig) {
        thresholds = config.thermal
        wait = RecoveryWait(baseMs: config.recoveryStableMs, relapseWindowMs: Self.relapseWindowMs)
    }

    mutating func accept(_ input: ThermalInput, at atMs: Int64) {
        status.update(input.status, at: atMs)
        camera.update(input.cameraStatus, at: atMs)
        headroom.update(input.headroom.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }, at: atMs)
        batteryC.update(input.batteryC.flatMap { Self.plausibleBatteryC.contains($0) ? $0 : nil }, at: atMs)
        if isCool, (headroom.value ?? 0) >= thresholds.warmHeadroom { headroomDistrusted = true }
        advance(to: atMs)
    }

    /// 時刻だけを進める。最後に測った値が続いているとみなす。
    mutating func advance(to atMs: Int64) {
        let level = step.level
        guard let demand = demand(margin: false), let held = self.demand(margin: true) else {
            coolSince = nil
            hotSince = nil
            return
        }
        if demand.level > level {
            step = .first(of: demand.level)
            coolSince = nil
            hotSince = demand.sustained ? atMs : nil
            wait.onWorse(at: atMs)
        } else if held.level >= level {
            coolSince = nil
            if demand.level < level || !demand.sustained {
                hotSince = nil
            } else {
                let since = hotSince ?? atMs
                hotSince = since
                if atMs &- since >= Self.escalateAfterMs { step = .last(of: level) }
            }
        } else {
            hotSince = nil
            let since = coolSince ?? atMs
            coolSince = since
            if atMs &- since >= wait.currentMs(at: atMs) {
                // ここは held.level < level なので、必ず1つ下がある。
                let lower = ThermalLevel.allCases[level.rank - 1]
                // 戻した先でも「長く続いた」方から入る。冷えたばかりで一気に負荷を戻さないため。
                step = .last(of: lower)
                coolSince = held.level < lower ? atMs : nil
                wait.onRecovered(at: atMs)
            }
        }
    }

    /// 予測のほかの値が、そろって冷えていると言っているか。電池の温度が取れないときは、確かめようがないので false。
    private var isCool: Bool {
        guard let battery = batteryC.value else { return false }
        return battery < Self.coolBatteryC && (status.value ?? .none) == .none && (camera.value ?? .none) == .none
    }

    private struct Demand {
        let level: ThermalLevel
        /// この熱さが続いたら、同じ段の中でもう一段落とすべきか。
        let sustained: Bool
    }

    /// 値が1つも無ければ nil。`margin` なら、境目を差の分だけ下げて見る（戻してよいかの判断用）。
    private func demand(margin: Bool) -> Demand? {
        let t = thresholds
        let c = margin ? t.hysteresisC : 0
        let h = margin ? t.hysteresisHeadroom : 0
        let all = [
            status.value.map(Self.demand(status:)),
            camera.value.map(Self.demand(status:)),
            batteryC.value.map {
                Self.demand($0, warm: t.warmBatteryC - c, hot: t.hotBatteryC - c, critical: t.criticalBatteryC - c)
            },
            (headroomDistrusted ? nil : headroom.value).map {
                Self.demand($0, warm: t.warmHeadroom - h, hot: t.hotHeadroom - h, critical: .infinity)
            },
        ].compactMap(\.self)
        guard let worst = all.map(\.level).max() else { return nil }
        return Demand(level: worst, sustained: all.contains { $0.level == worst && $0.sustained })
    }

    /// iOS の fair（light）は撮影中はほとんどいつも出るので、続いても美肌までは落とさない。
    private static func demand(status: ThermalStatus) -> Demand {
        switch status {
        case .none: Demand(level: .normal, sustained: false)
        case .light: Demand(level: .warm, sustained: false)
        case .moderate: Demand(level: .warm, sustained: true)
        case .severe: Demand(level: .hot, sustained: true)
        case .critical, .emergency, .shutdown: Demand(level: .critical, sustained: true)
        }
    }

    private static func demand(_ value: Float, warm: Float, hot: Float, critical: Float) -> Demand {
        if value >= critical { return Demand(level: .critical, sustained: true) }
        if value >= hot { return Demand(level: .hot, sustained: true) }
        if value >= warm { return Demand(level: .warm, sustained: true) }
        return Demand(level: .normal, sustained: false)
    }

    /// センサー1つぶんの最後の値。少しのあいだ取れなくても使い続け、`staleAfterMs` を過ぎたら無いものとして扱う。
    private struct Reading<Value: Sendable>: Sendable {
        private(set) var value: Value?
        private var measuredAtMs: Int64 = 0

        mutating func update(_ new: Value?, at atMs: Int64) {
            if let new {
                value = new
                measuredAtMs = atMs
            } else if atMs &- measuredAtMs > ThermalGovernor.staleAfterMs {
                value = nil
            }
        }
    }
}
