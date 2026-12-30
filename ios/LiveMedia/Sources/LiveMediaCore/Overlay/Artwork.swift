import Foundation
import LiveCore

/// 絵に起こす中身。これが前と等しいあいだは、絵を作り直さない（仕様2章）。
/// 動かしただけ・回しただけ・濃さを変えただけでは変わらないように、置き場所は入れない。
public enum Artwork: Hashable, Sendable {
    case image(assetId: String)
    case text(TextArt)
    /// 絵文字1つ（感情の効果）。
    case emoji(String)
    /// 1色で塗る（待機の絵の地）。
    case solid(color: String)
}

/// `width`・`height` は貼り付けの枠の大きさ（基準の画面での画素）。
public struct TextArt: Hashable, Sendable {
    public var lines: Paragraphs
    public var style: TextStyle
    public var width: Int
    public var height: Int
    public var imageAssetId: String?
    /// 折り返さずに1行で書く（流す文字）。枠の幅からはみ出してよい。
    public var singleLine = false
}

/// `heading` は投稿者の名前や額。無ければ本文だけ。
public struct Paragraphs: Hashable, Sendable {
    public var heading: String?
    public var body: String

    var isEmpty: Bool { body.isBlank && (heading?.isBlank ?? true) }
}

extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}

/// 絵を作る大きさの基準。配信の解像度を熱で下げても作り直さずに済むよう、いつも 1080p で作って GPU で縮める。
public struct DesignCanvas: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public static let shortSide = 1_080

    public init(_ orientation: Orientation) { (width, height) = Geometry.canvas(.p1080, orientation) }
}

enum OverlayPlanner {
    /// 指で大きく広げても、GPU の上限とメモリを超えない。
    static let maxSide = 2_048

    /// この貼り付けに要る絵。描かないものは nil（空の文字・固定の無いとき・通知の無いとき）。
    /// 映像として別に描くものと、画面の側が絵で渡すもの（ウィジェット・QR・重ねるコメント・お絵描き）も nil。
    static func artwork(
        _ layer: Layer, content: OverlayContent, clockText: (Layer.Clock) -> String, canvas: DesignCanvas, moving: Bool = true
    ) -> Artwork? {
        switch layer {
        case .image(let l): return .image(assetId: l.assetId)
        case .text(let l):
            // 動きを止めているあいだは、流す文字も折り返して全部を見せる。
            let flowing = moving && l.motion == .scroll
            let words = flowing ? l.text.replacingOccurrences(of: "\n", with: " ") : l.text
            return text(Paragraphs(body: words), l.style, l.frame, canvas, singleLine: flowing)
        case .clock(let l): return text(Paragraphs(body: clockText(l)), l.style, l.frame, canvas)
        case .pinnedComment(let l):
            return content.pinnedComment.flatMap { text(ChatWords.pinned($0, showAuthor: l.showAuthor), l.style, l.frame, canvas) }
        case .alert(let l):
            guard let event = content.alert, shows(l, event) else { return nil }
            return text(ChatWords.alert(event), l.style, l.frame, canvas, imageAssetId: l.imageAssetId)
        case .captions(let l): return content.caption.flatMap { text(Paragraphs(body: $0), l.style, l.frame, canvas) }
        case .camera, .cameraPip, .widget, .feed, .playlist, .qr, .comments, .drawing: return nil
        }
    }

    /// この通知を、この貼り付けで知らせるか。
    static func shows(_ layer: Layer.Alert, _ support: SupportEvent) -> Bool {
        switch support.event {
        case .superChat(let e): e.tier >= layer.minTier
        case .superSticker(let e): e.tier >= layer.minTier
        case .newMember, .memberMilestone, .membershipGift: layer.showMembers
        // 贈った側の通知で知らせている。受け取った人の数だけ鳴らさない。
        case .membershipGiftReceived(let e): layer.showMembers && e.giftEventId == nil
        // ジュエルのギフトには段が無い。段で絞っていても知らせる（黙って落とすより、出す方が害が小さい）。
        default: true
        }
    }

    /// 場面の中の、通知を出す貼り付け。出さない通知なら nil。
    static func alertLayer(_ scene: Scene, _ event: SupportEvent) -> Layer.Alert? {
        for case .alert(let layer) in scene.layers where layer.visible && shows(layer, event) { return layer }
        return nil
    }

    static func text(
        _ lines: Paragraphs, _ style: TextStyle, _ frame: Frame, _ canvas: DesignCanvas, imageAssetId: String? = nil, singleLine: Bool = false
    ) -> Artwork? {
        if lines.isEmpty, imageAssetId == nil { return nil }
        func side(_ part: Float, of whole: Int) -> Int { min(max(Int((part * Float(whole)).rounded()), 1), maxSide) }
        return .text(TextArt(
            lines: lines, style: style, width: side(frame.width, of: canvas.width), height: side(frame.height, of: canvas.height),
            imageAssetId: imageAssetId, singleLine: singleLine
        ))
    }
}

/// コメントと通知の、映像に載せる言葉。
enum ChatWords {
    static func pinned(_ event: ChatEvent, showAuthor: Bool) -> Paragraphs {
        switch event {
        case .text(let e): return Paragraphs(heading: showAuthor ? e.author.displayName : nil, body: e.text)
        case .superChat(let e):
            return Paragraphs(heading: (showAuthor ? "\(e.author.displayName)  " : "") + e.amount.display, body: e.text)
        case .notice(let e): return Paragraphs(body: e.text)
        case .poll(let e): return Paragraphs(heading: e.question, body: e.options.map { "・\($0.text)" }.joined(separator: "\n"))
        default:
            // 消えた知らせは固定できない。何も出さない。
            guard let support = SupportEvent(event) else { return Paragraphs(body: "") }
            var words = alert(support)
            if !showAuthor { words.heading = nil }
            return words
        }
    }

    static func alert(_ support: SupportEvent) -> Paragraphs {
        let name = "\(support.author.displayName) さん"
        return switch support.event {
        case .superChat(let e): Paragraphs(heading: "\(name)  \(e.amount.display)", body: e.text)
        case .superSticker(let e): Paragraphs(heading: "\(name)  \(e.amount.display)", body: e.altText)
        case .newMember(let e): Paragraphs(heading: name, body: e.isUpgrade ? "メンバーシップのレベルが上がりました" : "メンバーになりました")
        case .memberMilestone(let e): Paragraphs(heading: "\(name)  メンバー歴 \(e.months) か月", body: e.text)
        case .membershipGift(let e): Paragraphs(heading: name, body: "メンバーシップを \(e.count) 件贈りました")
        case .membershipGiftReceived: Paragraphs(heading: name, body: "メンバーシップを受け取りました")
        case .gift(let e): Paragraphs(heading: name, body: e.comboCount > 1 ? "\(e.name) × \(e.comboCount)" : e.name)
        default: Paragraphs(heading: name, body: "")
        }
    }
}

/// 通知の出入り。同じ通知は、決めた長さだけ出して消す。
struct AlertTimeline {
    struct Look: Equatable {
        var opacity: Float
        var scale: Float
    }

    private static let inMs: Float = 300
    private static let outMs: Float = 400
    private var key: String?
    private var startedAtMs: Int64 = 0

    /// 新しい通知なら true。音を鳴らすきっかけにする。
    mutating func update(_ event: SupportEvent?, nowMs: Int64) -> Bool {
        let next = event?.event.dedupeKey
        if next == key { return false }
        key = next
        startedAtMs = nowMs
        return next != nil
    }

    /// いまの見え方。出し終わっていれば nil。
    func look(durationMs: Int64, nowMs: Int64) -> Look? {
        let t = nowMs - startedAtMs
        guard key != nil, (0..<durationMs).contains(t) else { return nil }
        let entering = min(Float(t) / Self.inMs, 1)
        let leaving = min(Float(durationMs - t) / Self.outMs, 1)
        // 出るときだけ少し小さい所から広げる。終わりは静かに消す。
        let eased = 1 - (1 - entering) * (1 - entering)
        return Look(opacity: min(eased, leaving), scale: 0.85 + 0.15 * eased)
    }
}

/// 固定したコメントを、決めた長さで消す（F-26）。
struct PinTimeline {
    private var key: String?
    private var startedAtMs: Int64 = 0

    mutating func update(_ event: ChatEvent?, nowMs: Int64) {
        let next = event?.dedupeKey
        if next == key { return }
        key = next
        startedAtMs = nowMs
    }

    func isShown(hideAfterMs: Int64?, nowMs: Int64) -> Bool { hideAfterMs.map { nowMs - startedAtMs < $0 } ?? true }
}

/// 時計の文字。書式の道具を使い回し、端末の時間帯と言葉が変わったら（旅先で飛行機を降りた）作り直す。1つのスレッドから使う。
final class ClockText {
    private struct Key: Hashable {
        let pattern: String
        let zone: String
        let locale: String
    }

    private static let maxFormats = 20
    private var formats: [Key: DateFormatter] = [:]
    private var texts: [Key: (second: Int64, text: String)] = [:]

    func format(_ layer: Layer.Clock, epochMs: Int64) -> String {
        let zone = layer.timeZone.flatMap(TimeZone.init(identifier:)) ?? .autoupdatingCurrent
        let key = Key(pattern: layer.pattern, zone: zone.identifier, locale: Locale.current.identifier)
        // 毎コマ書式を通さない。秒が変わるまで同じ文字を使う。
        let second = epochMs / 1_000
        if let kept = texts[key], kept.second == second { return kept.text }
        if formats.count > Self.maxFormats {
            formats.removeAll()
            texts.removeAll()
        }
        let format = formats[key] ?? {
            let new = DateFormatter()
            new.locale = Locale(identifier: key.locale)
            new.timeZone = zone
            new.dateFormat = key.pattern
            return new
        }()
        formats[key] = format
        let text = format.string(from: Date(timeIntervalSince1970: Double(second)))
        texts[key] = (second, text)
        return text
    }
}
