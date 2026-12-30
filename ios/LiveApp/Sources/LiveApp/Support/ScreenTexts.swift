import Foundation
import LiveCore
import LiveMediaCore

public func orientationText(_ orientation: Orientation) -> String { orientation == .portrait ? "縦" : "横" }

public func dimText(minutes: Int) -> String { minutes == 0 ? "しない" : "操作しないまま\(minutes)分" }

public func scaleText(_ scale: Float) -> String {
    switch scale {
    case ..<1: "小さめ"
    case 1: "ふつう"
    case ..<1.5: "大きめ"
    default: "とても大きい"
    }
}

public func zoomText(_ zoom: Float) -> String {
    let tenths = Int((zoom * 10).rounded())
    return tenths % 10 == 0 ? "\(tenths / 10)x" : "\(tenths / 10).\(tenths % 10)x"
}

/// 1回で選べる倍率。
public func zoomSteps(_ camera: CameraCapabilities) -> [Float] {
    let steps = [Float(0.5), 1, 2, 4].filter { $0 >= camera.minZoom && $0 <= camera.maxZoom }
    return steps.count < 2 ? [] : steps
}

public func signedText(_ value: Float) -> String {
    let percent = Int((value * 100).rounded())
    return percent > 0 ? "+\(percent)" : "\(percent)"
}

public func exposureText(_ ev: Float) -> String {
    let tenths = Int((ev * 10).rounded())
    guard tenths != 0 else { return "0" }
    return "\(tenths > 0 ? "+" : "-")\(abs(tenths) / 10).\(abs(tenths) % 10)"
}

/// シャッター速度。1秒より短ければ分数で言う。
public func shutterText(_ seconds: Double) -> String { seconds >= 1 ? "\(Int(seconds.rounded()))秒" : "1/\(Int((1 / seconds).rounded()))" }

/// 時計の貼り付けの、いまの見え方。映像の側と同じ形式の文字（Unicode の日付の形）を使う。
public func clockPreview(_ layer: Layer.Clock, at date: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    if let name = layer.timeZone {
        guard let zone = TimeZone(identifier: name) else { return "--:--" }
        formatter.timeZone = zone
    }
    formatter.dateFormat = layer.pattern
    return formatter.string(from: date)
}

public let clockPatterns = ["HH:mm", "HH:mm:ss", "M/d HH:mm", "yyyy/M/d (E) HH:mm"]

extension SpamReason {
    public var text: String {
        switch self {
        case .repeated: "同じ文のくり返し"
        case .flood: "短い間の連投"
        case .copiedLink: "何人もが貼っているリンク"
        }
    }
}

extension ChatAuthor {
    public var role: String? {
        if isOwner { "配信者" } else if isModerator { "モデレーター" } else if isMember { "メンバー" } else { nil }
    }
}

extension ReactionKind {
    public var label: String {
        switch self {
        case .laugh: "笑い"
        case .surprise: "驚き"
        case .love: "好き"
        case .sad: "悲しい"
        case .angry: "怒り"
        case .clap: "拍手"
        case .cheer: "応援"
        case .thanks: "ありがとう"
        }
    }

    /// SF Symbols の名前。
    public var symbol: String {
        switch self {
        case .laugh: "face.smiling"
        case .surprise: "exclamationmark.2"
        case .love: "heart.fill"
        case .sad: "drop.fill"
        case .angry: "flame.fill"
        case .clap: "hands.clap.fill"
        case .cheer: "flag.fill"
        case .thanks: "gift.fill"
        }
    }
}

extension TextMotion {
    public var label: String {
        switch self {
        case .none: "動かさない"
        case .scroll: "流す"
        case .pulse: "明滅"
        case .bounce: "揺らす"
        }
    }
}

extension Layer {
    /// SF Symbols の名前。
    public var symbol: String {
        switch self {
        case .camera: "video.fill"
        case .cameraPip: "pip.fill"
        case .image: "photo"
        case .text: "textformat"
        case .clock: "clock"
        case .pinnedComment: "pin.fill"
        case .alert: "heart.fill"
        case .widget: "globe"
        case .feed(let feed): feed.source == .screen ? "iphone" : "web.camera"
        case .playlist: "play.rectangle.on.rectangle"
        case .qr: "qrcode"
        case .comments: "text.bubble"
        case .captions: "captions.bubble"
        case .drawing: "scribble"
        }
    }
}

extension AssetKind {
    public var label: String {
        switch self {
        case .image: "画像"
        case .animation: "動く画像"
        case .video: "動画"
        case .audio: "曲・音"
        }
    }

    public var symbol: String {
        switch self {
        case .image: "photo"
        case .animation: "photo.stack"
        case .video: "film"
        case .audio: "music.note"
        }
    }
}

/// ウィジェットに使える URL か。
public func isWidgetURL(_ text: String) -> Bool {
    text.lowercased().hasPrefix("https://") && text.count > "https://".count + 3 && !text.contains(where: \.isWhitespace)
}

// MARK: まとめ

public func stabilityText(_ summary: SessionSummary) -> String {
    summary.disconnects == 0
        ? "一度も途切れませんでした"
        : "途切れた回数 \(summary.disconnects)・合わせて\(durationText(ms: summary.disconnectedMs))"
}

public struct RecapFact: Equatable, Sendable, Identifiable {
    public let label: String
    public let value: String
    public var note: String?
    public var id: String { label }
}

/// 測れなかったものは出さない（0 と見分けがつかなくなるため）。
public func recapFacts(_ summary: SessionSummary) -> [RecapFact] {
    var facts: [RecapFact] = []
    if let peak = summary.peakViewers { facts.append(RecapFact(label: "いちばん多いときの視聴", value: "\(countText(peak))人")) }
    if summary.chatReceived > 0 { facts.append(RecapFact(label: "コメント", value: "\(countText(summary.chatReceived))件")) }
    facts.append(RecapFact(label: "平均の送信", value: speedText(kbps: summary.averageKbps)))
    if summary.averageFps > 0 {
        let tenths = Int((summary.averageFps * 10).rounded())
        let dropped = summary.droppedByEncoder + summary.droppedByNetwork
        facts.append(RecapFact(label: "平均のコマ数", value: "\(tenths / 10).\(tenths % 10)", note: dropped > 0 ? "落としたコマ \(countText(dropped))" : nil))
    }
    if let used = summary.batteryPercentUsed, used > 0 {
        facts.append(RecapFact(label: "使った電池", value: "\(used)%"))
    }
    if let severe = summary.severeMs, severe > 0 {
        facts.append(RecapFact(label: "とても熱い状態", value: durationText(ms: severe)))
    }
    return facts
}

/// 通貨ごとの合計。通貨をまたいでは足さない。
public func moneyText(_ total: MoneyTotal) -> String {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.numberStyle = .currency
    formatter.currencyCode = total.currency
    let value = Decimal(total.micros) / 1_000_000
    return formatter.string(from: value as NSDecimalNumber) ?? "\(total.currency) \(value)"
}

public func latencyText(_ latency: Latency) -> String {
    switch latency {
    case .normal: "画質を優先"
    case .low: "短い"
    case .ultraLow: "とても短い"
    }
}

public func adText(_ schedule: AdSchedule) -> String {
    switch schedule {
    case .off: "自動では入れない"
    case .every(let seconds): "\(seconds / 60)分ごと"
    case .byYouTube: "YouTube にまかせる"
    }
}

/// 選べる広告の間隔（分）。
public let adMinutes = [12, 30, 60]
