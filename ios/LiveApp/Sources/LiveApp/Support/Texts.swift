import Foundation
import LiveCore

// 画面に出す言葉（Android の `ui/Format.kt` と同じ）。

private func fixed(_ value: Double, _ digits: Int) -> String {
    String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value)
}

private func padded(_ value: Int64) -> String { value < 10 ? "0\(value)" : "\(value)" }

/// `1:02:03`・`4:05`。
public func clockText(ms: Int64) -> String {
    let total = max(ms / 1_000, 0)
    let (hours, minutes, seconds) = (total / 3_600, total / 60 % 60, total % 60)
    return hours > 0 ? "\(hours):\(padded(minutes)):\(padded(seconds))" : "\(minutes):\(padded(seconds))"
}

/// `1時間2分`・`45秒`。
public func durationText(ms: Int64) -> String {
    let total = max(ms / 1_000, 0)
    let (hours, minutes) = (total / 3_600, total / 60 % 60)
    if hours > 0 { return minutes > 0 ? "\(hours)時間\(minutes)分" : "\(hours)時間" }
    return minutes > 0 ? "\(minutes)分" : "\(total)秒"
}

public func speedText(kbps: Int) -> String { "\(fixed(Double(kbps) / 1_000, 1)) Mbps" }

public func temperatureText(_ celsius: Float) -> String { "\(fixed(Double(celsius), 0))℃" }

public func countText(_ count: Int64) -> String {
    var text = String(count.magnitude)
    var from = text.count - 3
    while from > 0 {
        text.insert(",", at: text.index(text.startIndex, offsetBy: from))
        from -= 3
    }
    return count < 0 ? "-" + text : text
}

public func sizeText(bytes: Int64) -> String {
    bytes >= 1_000_000_000 ? "\(fixed(Double(bytes) / 1e9, 1)) GB" : "\(fixed(Double(bytes) / 1e6, 0)) MB"
}

/// YouTube と同じ数え方（UTF-16）で `limit` まで。絵文字の途中では切らない。
public func clipped(_ text: String, to limit: Int) -> String {
    var room = limit
    let kept = text.prefix { character in
        room -= String(character).utf16.count
        return room >= 0
    }
    return kept.endIndex == text.endIndex ? text : String(kept)
}

/// 改行を抜いて、`limit` までにする。
public func oneLine(_ text: String, _ limit: Int) -> String { clipped(text.contains(where: \.isNewline) ? text.filter { !$0.isNewline } : text, to: limit) }

public func resolutionText(_ resolution: Resolution) -> String { "\(resolution.shortSide)p" }

public func qualityText(_ target: QualityTarget) -> String { "\(resolutionText(target.resolution))・\(target.fps)コマ" }

public func privacyText(_ privacy: Privacy) -> String {
    switch privacy {
    case .public: "公開"
    case .unlisted: "限定公開"
    case .private: "非公開"
    }
}

/// `1月5日 9:03`。
public func dateTimeText(epochMs: Int64, zone: TimeZone = .current) -> String {
    let c = parts(epochMs, zone)
    return "\(c.month ?? 0)月\(c.day ?? 0)日 \(timeText(epochMs: epochMs, zone: zone))"
}

public func timeText(epochMs: Int64, zone: TimeZone = .current) -> String {
    let c = parts(epochMs, zone)
    return "\(c.hour ?? 0):\(padded(Int64(c.minute ?? 0)))"
}

private func parts(_ epochMs: Int64, _ zone: TimeZone) -> DateComponents {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.dateComponents([.month, .day, .hour, .minute], from: Date(timeIntervalSince1970: Double(epochMs) / 1_000))
}

/// 理由と、次にすること。
public struct Guidance: Equatable, Sendable {
    public let title: String
    public let body: String

    public init(_ title: String, _ body: String) {
        self.title = title
        self.body = body
    }
}

extension StartFailure {
    public var guidance: Guidance {
        switch self {
        case .noStreamKey: Guidance("配信キーを入れてください", "保存した配信キーを読めませんでした。もう一度入れると配信できます。")
        case .permission: Guidance("カメラとマイクを使えません", "端末の設定で、カメラとマイクを許可してください。")
        case .camera: Guidance("カメラを開けません", "カメラを使っているアプリを閉じてから、もう一度始めてください。")
        case .microphone: Guidance("マイクを使えません", "通話や録音をしているアプリを閉じてから、もう一度始めてください。")
        case .encoder: Guidance("映像を作れません", "設定で解像度を下げるか、端末を再起動してください。")
        case .rejected: Guidance("YouTube に断られました", "配信キーが合っているか、別の端末で同じキーを使っていないか確かめてください。")
        case .signIn: Guidance("ログインし直してください", "YouTube のログインが切れています。")
        case .liveNotEnabled: Guidance("ライブ配信が有効になっていません", "YouTube でライブ配信を有効にしてください。初めてのときは、使えるまで最大24時間かかります。")
        case .quota: Guidance("今日はログインでの配信を始められません", "YouTube の1日の上限に達しました。配信キーなら配信できます。")
        case .network: Guidance("YouTube につながりません", "回線を確かめて、もう一度始めてください。")
        case .broadcastEnded: Guidance("この配信は終わっています", "新しい配信を始めてください。")
        case .background: Guidance("配信を始められませんでした", "アプリを開いたまま、もう一度始めてください。")
        case .other: Guidance("配信を始められませんでした", "もう一度始めてください。続くときは、設定の「要望を送る」から知らせてください。")
        }
    }
}

extension ChatEvent {
    /// 投げ銭・加入の見出し。普通のコメントなら nil。
    public var headline: String? {
        switch self {
        case .superChat(let e): e.amount.display
        case .superSticker(let e): "\(e.amount.display)・ステッカー"
        case .newMember(let e): e.isUpgrade ? "メンバーの段が上がりました" : "メンバーになりました"
        case .memberMilestone(let e): "メンバー \(e.months) か月"
        case .membershipGift(let e): "メンバーシップを\(e.count)人に贈りました"
        case .membershipGiftReceived: "メンバーシップを受け取りました"
        case .gift(let e): e.comboCount > 1 ? "\(e.name) × \(e.comboCount)" : e.name
        case .poll(let e): e.isOpen ? "投票が始まりました" : "投票が終わりました"
        case .text, .notice, .deleted, .userBanned: nil
        }
    }

    public var body: String {
        switch self {
        case .text(let e): e.text
        case .superChat(let e): e.text
        case .superSticker(let e): e.altText
        case .memberMilestone(let e): e.text
        case .newMember(let e): e.level
        case .membershipGift(let e): e.level
        case .membershipGiftReceived(let e): e.level
        case .gift(let e): e.jewels > 0 ? "\(countText(Int64(e.jewels))) Jewels" : e.altText
        case .poll(let e): e.question
        case .notice(let e): e.text
        case .deleted, .userBanned: ""
        }
    }
}
