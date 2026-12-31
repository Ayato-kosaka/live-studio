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

    public let text: String
    public var tone = NoticeTone.warning
    /// SF Symbols の名前。
    public var icon = "exclamationmark.triangle.fill"
    public var action: Action?
    /// 起きてからの時間を後ろに足す。単調時計。
    public var sinceMs: Int64?
    /// この時刻までの残りを後ろに足す。単調時計。
    public var untilMs: Int64?

    static let hiddenCamera = ScreenNotice(text: "カメラを隠しています。", tone: .info, icon: "video.slash.fill", action: .showCamera)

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
    if !device.online { return ScreenNotice(text: "回線がつながっていません。", icon: "wifi.slash") }
    if let percent = device.batteryPercent, percent < 20, device.charging != true {
        return ScreenNotice(text: "電池が残り\(percent)%です。充電しながらの配信をおすすめします。", icon: "battery.25percent")
    }
    guard let suggestion, suggestion.config.target != settings.quality, suggestion.reasons.contains(where: { $0 != .usage }) else { return nil }
    let why = suggestion.reasons.contains(.heatHistory) ? "熱くなりにくい" : "途切れにくい"
    return ScreenNotice(text: "\(why)\(qualityText(suggestion.config.target))で始めます。", tone: .info, icon: "sparkles", action: .useOwnSettings)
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

/// 配信中の知らせ。いちばん先に知らせることから2つまで。
public func liveNotices(
    status: LiveStatus, device: DeviceState, chat: ChatConnection?, scene: Scene? = nil, externalCamera: ExternalCameraState = .off
) -> [ScreenNotice] {
    guard status.stage == .live else { return [] }
    var notices: [ScreenNotice] = []
    if let broadcast = status.broadcast?.status, broadcast == .complete || broadcast == .revoked {
        notices.append(ScreenNotice(text: "この配信は YouTube で終わっています。", tone: .danger, action: .end))
    }
    if status.engine.isFailed || status.engine == .preparing {
        notices.append(ScreenNotice(text: "映像が止まりました。立て直しています。", tone: .danger, icon: "video.slash.fill"))
    } else if status.isHolding {
        notices.append(ScreenNotice(text: "\(status.delayMs / 1_000)秒遅らせて送ります。届き始めるまでお待ちください。", tone: .info, icon: "timer"))
    } else if status.publish == .failed(.rejected) {
        notices.append(ScreenNotice(text: "YouTube に断られました。別の端末で配信していないか確かめてください。", tone: .danger))
    } else if !status.publish.isLive {
        let lost: Int64? = if case .reconnecting(let lostAtMs, _, _, _) = status.publish { lostAtMs } else { nil }
        notices.append(ScreenNotice(
            text: device.online ? "YouTube につなぎ直しています" : "圏外です。戻ったら自動でつなぎます", tone: .danger, icon: "wifi.slash", sinceMs: lost
        ))
    }
    if let end = status.openingEndsAtMs {
        notices.append(ScreenNotice(text: "オープニングを流しています", tone: .info, icon: "play.circle", action: .skipOpening, untilMs: end))
    }
    if status.camera.off {
        notices.append(.hiddenCamera)
    } else if status.problems.contains(.cameraBusy) || status.problems.contains(.camera) {
        notices.append(ScreenNotice(text: "ほかのアプリがカメラを使っています。閉じると映像が戻ります。", icon: "video.slash.fill"))
    }
    if status.problems.contains(.feed), scene?.shows(.externalCamera) == true, case .waiting = externalCamera {
        notices.append(ScreenNotice(text: "外部カメラの映像が届いていません。", icon: "video.slash.fill", action: .openExternalCamera))
    } else if status.problems.contains(.feed), scene?.shows(.screen) == true {
        notices.append(ScreenNotice(text: "画面はまだ映っていません。", tone: .info, icon: "iphone", action: .openScreenShare))
    }
    if status.mutedByCall, !status.micMuted {
        notices.append(ScreenNotice(text: "通話中なので、マイクを切っています。", icon: "phone.fill"))
    } else if status.problems.contains(.microphone) {
        notices.append(ScreenNotice(text: "ほかのアプリがマイクを使っています。声が配信に入っていません。", icon: "mic.slash.fill"))
    }
    if case .finished(_, let failure?) = status.recording {
        notices.append(ScreenNotice(
            text: failure == .noSpace ? "空き容量が少なく、録画を止めました。配信は続いています。" : "録画が止まりました。配信は続いています。",
            icon: "externaldrive.badge.exclamationmark"
        ))
    }
    if let quality = status.quality, status.publish.isLive {
        if quality.thermalLevel >= .hot {
            notices.append(ScreenNotice(text: "本体が熱いので、\(quality.resolution.shortSide)p・\(quality.fps)コマに下げ、顔の補正を止めています。", icon: "thermometer.high"))
        } else if quality.beauty < .full {
            notices.append(ScreenNotice(text: "本体が温まってきたので、顔の補正を軽くしています。", icon: "thermometer.medium"))
        } else if quality.limits.contains(.network) {
            notices.append(ScreenNotice(text: "回線が細いので、画質を下げています。", icon: "cellularbars"))
        }
    }
    if !status.setupProblems.isEmpty {
        notices.append(ScreenNotice(text: "\(status.setupProblems.map(\.label).joined(separator: "・"))を設定できませんでした。", action: .dismissSetup))
    }
    if status.startedLowered {
        notices.append(ScreenNotice(text: "選んだ画質を使えないので、下げて始めました。", action: .dismissLowered))
    }
    switch chat {
    case .quotaExhausted: notices.append(ScreenNotice(text: "今日はコメントをこれ以上読めません。配信は続いています。", icon: "text.bubble"))
    case .authRequired: notices.append(ScreenNotice(text: "コメントを読めません。配信のあとにログインし直してください。", icon: "text.bubble"))
    default: break
    }
    if status.bgmFailed { notices.append(ScreenNotice(text: "BGM の曲を開けません。「ほか」の「音」で選び直してください。", icon: "music.note")) }
    if status.captions == .unavailable { notices.append(ScreenNotice(text: "字幕を出せません。声は配信に入っています。", icon: "captions.bubble")) }
    if status.apiProblem { notices.append(ScreenNotice(text: "YouTube に反映できませんでした。", action: .dismissProblem)) }
    if let percent = device.batteryPercent, percent <= 10, device.charging != true {
        notices.append(ScreenNotice(text: "電池が残り\(percent)%です。充電してください。", icon: "battery.25percent"))
    }
    return Array(notices.prefix(2))
}

/// 省電力表示に出す、直してほしいこと。無ければ何も出さない。
public func dimLines(_ status: LiveStatus) -> [String] {
    var lines: [String] = []
    if !status.publish.isLive, !status.isHolding { lines.append("つなぎ直しています") }
    if !status.problems.subtracting([.feed]).isEmpty { lines.append("カメラかマイクが止まっています") }
    if status.quality?.limits.contains(.thermal) == true { lines.append("本体が熱くなっています") }
    return lines
}

extension LiveStatus {
    /// 遅らせて送る分を溜めていて、まだ何も届いていない（映像を作り直したときの、つなぎ直しも含む）。
    var isHolding: Bool { delayMs > 0 && (publish == .delayed || publish == .connecting) }
}

extension PublishState {
    public var isReconnecting: Bool { if case .reconnecting = self { true } else { false } }
}
