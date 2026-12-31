import LiveCore
import LiveMediaCore
import LiveStream

public enum NoticeTone: Sendable {
    case info
    case warning
    case danger
}

/// 画面に出す知らせ1つ。起きていることと、次の一手。
public struct ScreenNotice: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case retryPreview
        case useOwnSettings
        case end
        case dismissProblem
        case dismissLowered
        case dismissSetup
        case showCamera
        case skipOpening
        case openExternalCamera
        case openScreenShare

        public var label: String {
            switch self {
            case .retryPreview: "もう一度"
            case .useOwnSettings: "設定どおりにする"
            case .end: "終える"
            case .showCamera: "戻す"
            case .skipOpening: "本編へ"
            case .openExternalCamera: "見る"
            case .openScreenShare: "映す"
            case .dismissProblem, .dismissLowered, .dismissSetup: "閉じる"
            }
        }
    }

    /// 知らせの頭に付ける絵。形は画面の側が持つ。
    public enum Icon: CaseIterable, Sendable {
        case warning, cameraOff, micOff, signalOff, signal, battery, heat, storage, call
        case auto, wait, playlist, screen, comment, music, captions
    }

    public let text: String
    public var tone = NoticeTone.warning
    public var icon = Icon.warning
    public var action: Action?
    /// 起きてからの時間を後ろに足す。単調時計。
    public var sinceMs: Int64?
    /// この時刻までの残りを後ろに足す。単調時計。
    public var untilMs: Int64?

    static let hiddenCamera = ScreenNotice(text: "カメラを隠しています。", tone: .info, icon: .cameraOff, action: .showCamera)

    /// 時間を足した文。
    public func text(atMs nowMs: Int64) -> String {
        guard let time = sinceMs.map({ nowMs - $0 }) ?? untilMs.map({ $0 - nowMs }) else { return text }
        return "\(text)　\(clockText(ms: max(time, 0)))"
    }
}

/// 準備の画面の知らせ。いちばん先に直すこと1つだけ。
public func prepareNotice(status: LiveStatus, device: DeviceState, settings: AppSettings, suggestion: StartSuggestion?) -> ScreenNotice? {
    if case .failed(let cause) = status.engine {
        return ScreenNotice(text: cause.text, tone: .danger, action: .retryPreview)
    }
    if status.camera.off { return .hiddenCamera }
    if status.problems.contains(.cameraBusy) { return ScreenNotice(text: "ほかのアプリがカメラを使っています。") }
    if !device.online { return ScreenNotice(text: "回線がつながっていません。", icon: .signalOff) }
    if let percent = device.batteryPercent, percent < 20, device.charging != true {
        return ScreenNotice(text: "電池が残り\(percent)%です。充電しながらの配信をおすすめします。", icon: .battery)
    }
    guard let suggestion, suggestion.config.target != settings.quality, suggestion.reasons.contains(where: { $0 != .usage }) else { return nil }
    let why = suggestion.reasons.contains(.heatHistory) ? "熱くなりにくい" : "途切れにくい"
    return ScreenNotice(text: "\(why)\(qualityText(suggestion.config.target))で始めます。", tone: .info, icon: .auto, action: .useOwnSettings)
}

extension EngineFailure {
    var text: String {
        switch self {
        case .camera, .cameraBusy: "カメラを開けません。ほかのアプリを閉じてください。"
        case .microphone: "マイクを使えません。ほかのアプリを閉じてください。"
        case .permission: "カメラとマイクを許可してください。"
        case .encoder, .gpu: "映像を作れません。解像度を下げてください。"
        case .feed: "外からの映像が届いていません。"
        case .background: "アプリを開くと、映像が戻ります。"
        }
    }
}

/// 小窓が動く映像ではないあいだ、準備の画面に出す理由。配信中は、熱の知らせの1文に含める。
/// iPhone で小窓が写真になるのは、熱のときだけ（1倍より広い絵でも、前後を同時に使える）。冷めれば自分で戻るので、押す操作は無い。
public func insetNotice(_ status: LiveStatus) -> ScreenNotice? {
    guard let how = status.heat.contains(.inset) ? "写真にして" : status.heat.contains(.insetHidden) ? "止めて" : nil else { return nil }
    return ScreenNotice(text: "端末が熱いため、小窓を\(how)います。冷めたら動く映像に戻します。", tone: .info, icon: .heat)
}

/// もう見て、閉じた知らせ。
public struct SeenNotices: Equatable, Sendable {
    /// 熱の知らせの文。落とす物が変われば、もう一度知らせる。
    public var heat: String?
    /// 電池の段（`batteryAlert`）。もっと減ったら、もう一度知らせる。
    public var battery: Int?
    /// カメラを切っていることを、映像の場所に大きく出している。
    public var camera = false

    public init(heat: String? = nil, battery: Int? = nil, camera: Bool = false) {
        self.heat = heat
        self.battery = battery
        self.camera = camera
    }
}

/// 配信中の知らせ。いちばん先に知らせることから2つまで。
public func liveNotices(
    status: LiveStatus, device: DeviceState, chat: ChatConnection?, scene: Scene? = nil, externalCamera: ExternalCameraState = .off,
    seen: SeenNotices = SeenNotices()
) -> [ScreenNotice] {
    guard status.stage == .live else { return [] }
    var notices: [ScreenNotice] = []
    if let broadcast = status.broadcast?.status, broadcast == .complete || broadcast == .revoked {
        notices.append(ScreenNotice(text: "この配信は YouTube で終わっています。", tone: .danger, action: .end))
    }
    if status.engine.isFailed || status.engine == .preparing {
        notices.append(ScreenNotice(text: "映像が止まりました。立て直しています。", tone: .danger, icon: .cameraOff))
    } else if status.isHolding {
        notices.append(ScreenNotice(text: "\(status.delayMs / 1_000)秒遅らせて送ります。届き始めるまでお待ちください。", tone: .info, icon: .wait))
    } else if status.publish == .failed(.rejected) {
        notices.append(ScreenNotice(text: "YouTube に断られました。別の端末で配信していないか確かめてください。", tone: .danger))
    } else if !status.publish.isLive {
        let lost: Int64? = if case .reconnecting(let lostAtMs, _, _, _) = status.publish { lostAtMs } else { nil }
        notices.append(ScreenNotice(
            text: device.online ? "YouTube につなぎ直しています" : "圏外です。戻ったら自動でつなぎます", tone: .danger, icon: .signalOff, sinceMs: lost
        ))
    }
    if let end = status.openingEndsAtMs {
        notices.append(ScreenNotice(text: "オープニングを流しています", tone: .info, icon: .playlist, action: .skipOpening, untilMs: end))
    }
    if status.camera.off {
        if !seen.camera { notices.append(.hiddenCamera) }
    } else if status.problems.contains(.cameraBusy) || status.problems.contains(.camera) {
        notices.append(ScreenNotice(text: "ほかのアプリがカメラを使っています。閉じると映像が戻ります。", icon: .cameraOff))
    }
    if status.problems.contains(.feed), scene?.shows(.externalCamera) == true, case .waiting = externalCamera {
        notices.append(ScreenNotice(text: "外部カメラの映像が届いていません。", icon: .cameraOff, action: .openExternalCamera))
    } else if status.problems.contains(.feed), scene?.shows(.screen) == true {
        notices.append(ScreenNotice(text: "画面はまだ映っていません。", tone: .info, icon: .screen, action: .openScreenShare))
    }
    if status.mutedByCall, !status.micMuted {
        notices.append(ScreenNotice(text: "通話中なので、マイクを切っています。", icon: .call))
    } else if status.problems.contains(.microphone) {
        notices.append(ScreenNotice(text: "ほかのアプリがマイクを使っています。声が配信に入っていません。", icon: .micOff))
    }
    if case .finished(_, let failure?) = status.recording {
        notices.append(ScreenNotice(
            text: failure == .noSpace ? "空き容量が少なく、録画を止めました。配信は続いています。" : "録画が止まりました。配信は続いています。",
            icon: .storage
        ))
    }
    if let quality = status.quality, status.publish.isLive {
        if let text = status.heatText, text != seen.heat { notices.append(ScreenNotice(text: text, icon: .heat)) }
        if quality.limits.contains(.network) {
            notices.append(ScreenNotice(text: "回線が細いので、画質を下げています。", icon: .signal))
        }
    }
    if !status.setupProblems.isEmpty {
        notices.append(ScreenNotice(text: "\(status.setupProblems.map(\.label).joined(separator: "・"))を設定できませんでした。", action: .dismissSetup))
    }
    if status.startedLowered {
        notices.append(ScreenNotice(text: "選んだ画質を使えないので、下げて始めました。", action: .dismissLowered))
    }
    switch chat {
    case .quotaExhausted: notices.append(ScreenNotice(text: "今日はコメントをこれ以上読めません。配信は続いています。", icon: .comment))
    case .authRequired: notices.append(ScreenNotice(text: "コメントを読めません。配信のあとにログインし直してください。", icon: .comment))
    // 送信も切れているあいだは、上のつなぎ直しの知らせだけにする。
    default: if status.publish.isLive, let text = status.chatStalledText { notices.append(ScreenNotice(text: text, tone: .info, icon: .comment)) }
    }
    if status.bgmFailed { notices.append(ScreenNotice(text: "BGM の曲を開けません。「ほか」の「音」で選び直してください。", icon: .music)) }
    if status.captions == .unavailable { notices.append(ScreenNotice(text: "字幕を出せません。声は配信に入っています。", icon: .captions)) }
    if status.apiProblem { notices.append(ScreenNotice(text: "YouTube に反映できませんでした。", action: .dismissProblem)) }
    if let percent = device.batteryPercent, let level = batteryAlert(device), level < seen.battery ?? 100 {
        notices.append(ScreenNotice(text: "電池が残り\(percent)%です。充電してください。", icon: .battery))
    }
    return Array(notices.prefix(2))
}

/// 省電力表示に出す、直してほしいこと。無ければ何も出さない。
public func dimLines(_ status: LiveStatus) -> [String] {
    var lines: [String] = []
    if !status.publish.isLive, !status.isHolding { lines.append("つなぎ直しています") }
    if !status.problems.subtracting([.feed]).isEmpty { lines.append("カメラかマイクが止まっています") }
    if let heat = status.heatText { lines.append(heat) }
    return lines
}

extension LiveStatus {
    /// 遅らせて送る分を溜めていて、まだ何も届いていない（映像を作り直したときの、つなぎ直しも含む）。
    var isHolding: Bool { delayMs > 0 && (publish == .delayed || publish == .connecting) }

    /// 熱のために落としているものを1文で。何も落としていなければ nil。
    /// 配信中の画面・省電力表示・配信の状態は、どれもこの文をそのまま出す。
    public var heatText: String? {
        guard let quality, !heat.isEmpty else { return nil }
        let size = [
            heat.contains(.resolution) ? "\(quality.resolution.shortSide)p" : nil,
            heat.contains(.fps) ? "\(quality.fps)コマ" : nil,
        ].compactMap(\.self)
        var face = [(HeatCut.accessory, "飾り"), (.makeup, "メイク"), (.skin, "肌の補正"), (.shape, "顔の形の補正")].filter { heat.contains($0.0) }.map(\.1)
        // 顔の形は最後まで残すので、それまで消えていれば、使っていた分は全部消えている。
        if face.count > 1, heat.contains(.shape) { face = ["顔の補正"] }
        let stopped = face + [heat.contains(.captions) ? "字幕" : nil, heat.contains(.insetHidden) ? "小窓" : nil].compactMap(\.self)
        let parts = [
            size.isEmpty ? nil : "\(size.joined(separator: "・"))に下げ",
            stopped.isEmpty ? nil : "\(stopped.joined(separator: "・"))を止め",
            heat.contains(.inset) ? "小窓を写真にし" : nil,
        ].compactMap(\.self)
        return "\(quality.thermalLevel >= .hot ? "本体が熱いので" : "本体が温まってきたので")、\(parts.joined(separator: "、"))ています。"
    }

    /// コメントのやり直しが続いているとき。送信も切れていたら、「配信は続いています」とは書かない。
    public var chatStalledText: String? {
        chatStalled ? "コメントを読み直しています。\(publish.isLive ? "配信は続いています。" : "")" : nil
    }
}

extension PublishState {
    public var isReconnecting: Bool { if case .reconnecting = self { true } else { false } }
}
