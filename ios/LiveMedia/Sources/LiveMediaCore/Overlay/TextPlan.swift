import Foundation
import LiveCore

/// `#AARRGGBB` の色。0〜1。透明度はまだ掛けていない。
public struct ArgbColor: Equatable, Sendable {
    public var red, green, blue, alpha: Float

    /// 読めない色は nil。場面は読み込むときに確かめてあるので、ふつうは起きない。
    public init?(_ text: String) {
        guard text.count == 9, text.hasPrefix("#"), text.dropFirst().allSatisfy(\.isHexDigit), let value = UInt32(text.dropFirst(), radix: 16) else { return nil }
        func part(_ shift: UInt32) -> Float { Float((value >> shift) & 0xFF) / 255 }
        (alpha, red, green, blue) = (part(24), part(16), part(8), part(0))
    }
}

/// 文字の貼り付けを絵にするときの、大きさと置き場所。字の寸法だけを枠組みに聞き、ほかは Android と同じ決まりで計算する。
///
/// 枠いっぱいではなく、字のある所だけの絵にする。透明な広い面を毎コマ重ねると、それだけで熱になるため。
public struct TextPlan<Body> {
    /// 組んでほしい字のまとまり。
    public struct Request: Equatable, Sendable {
        public var text: String
        public var size: Float
        public var bold: Bool
        public var width: Float
        /// これに入る行数で切り、入らない分は「…」にする。1行も入らなければ描かない。
        public var maxHeight: Float
        public var maxLines: Int
    }

    public struct Set {
        public var body: Body
        /// いちばん長い行の幅。
        public var width: Float
        public var height: Float

        public init(body: Body, width: Float, height: Float) {
            self.body = body
            self.width = width
            self.height = height
        }
    }

    public struct Block {
        public var set: Set
        public var y: Float
    }

    static var headingRatio: Float { 0.8 }
    /// 1080 の画面での画素。これより小さい字は読めない。
    static var minTextSize: Float { 10 }
    static var maxLines: Int { 40 }
    /// 流す文字の1行の長さ。GPU が受け取れる大きさの範囲。
    static var maxFlowingWidth: Int { 2_048 }

    /// 絵の大きさ（画素）。
    public let width, height: Int
    /// 縁取りの太さ。無ければ 0。
    public let outline: Float
    /// 下地の角の半径。
    public let cornerRadius: Float
    /// 字を寄せる側。左 0・中央 0.5・右 1。
    public let alignment: Float
    /// 字の置ける左の端と幅。各行は、この中で `alignment` に寄せる。
    public let left, innerWidth: Float
    /// 左上からの置き場所（画素）。
    public let image: (x: Float, y: Float, width: Float, height: Float)?
    public let blocks: [Block]
    /// 枠の中の置き場所。
    public let content: ContentRect

    /// `imageSize` は添える画像の大きさ。描くものが無ければ nil。
    ///
    /// 枠に入らない大きさを選ばれても、消さずに、入る大きさまで小さくする。段を決めておくのは、もっと大きくしても同じ大きさに落ち着くように。
    public init?(_ art: TextArt, imageSize: (width: Int, height: Int)?, set: (Request) -> Set?) {
        let wanted = art.style.size * Float(DesignCanvas.shortSide)
        var size = wanted
        var step = Float(DesignCanvas.shortSide) * 0.2
        while true {
            if let plan = Self(art, size: size, imageSize: imageSize, set: set) {
                self = plan
                return
            }
            while step >= wanted { step *= 0.95 }
            guard step >= Self.minTextSize, !(art.lines.body.isBlank && art.lines.heading?.isBlank ?? true) else { return nil }
            size = step
            step *= 0.95
        }
    }

    /// 見出しも本文も、1行ずつは入らなければ nil。
    private init?(_ art: TextArt, size: Float, imageSize: (width: Int, height: Int)?, set: (Request) -> Set?) {
        let style = art.style
        let outline: Float = style.outlineColor == nil ? 0 : size * 0.12
        // 縁取りと下地のぶん、字を内側に寄せる。
        let padding = (outline / 2 + (style.backgroundColor == nil ? 1 : size * 0.35)).rounded(.up)
        let maxWidth = art.singleLine ? Self.maxFlowingWidth : art.width
        let (roomX, roomY) = ((Float(maxWidth) - 2 * padding).rounded(.down), Float(art.height) - 2 * padding)
        guard roomX > 0, roomY > 0 else { return nil }

        let gap = size * 0.2
        // 画像は上半分まで。残りを字に使う。
        let picture = imageSize.map { image in
            let height = min(roomY * 0.5, roomX * Float(image.height) / Float(image.width))
            return (width: height * Float(image.width) / Float(image.height), height: height)
        }
        var left = roomY - (picture.map { $0.height + gap } ?? 0)
        var sets: [Set] = []
        func add(_ text: String, _ size: Float, _ bold: Bool, _ lines: Int) -> Bool {
            if text.isBlank { return true }
            guard let made = set(Request(text: text, size: size, bold: bold, width: roomX, maxHeight: left, maxLines: lines)) else { return false }
            sets.append(made)
            left -= made.height
            return true
        }
        guard add(art.lines.heading ?? "", size * Self.headingRatio, true, Self.maxLines),
              add(art.lines.body, size, style.bold, art.singleLine ? 1 : Self.maxLines),
              !sets.isEmpty || picture != nil else { return nil }

        let textHeight = sets.reduce(0) { $0 + $1.height }
        let contentHeight = textHeight + (picture.map { $0.height + (sets.isEmpty ? 0 : gap) } ?? 0)
        let contentWidth = min(roomX, max(sets.map(\.width).max() ?? 0, picture?.width ?? 0))
        width = min(max(Int((contentWidth + 2 * padding).rounded(.up)), 1), maxWidth)
        height = min(max(Int((contentHeight + 2 * padding).rounded(.up)), 1), art.height)
        alignment = switch style.align {
        case .left: 0
        case .center: 0.5
        case .right: 1
        }
        self.outline = outline
        cornerRadius = size * 0.25
        self.left = padding
        innerWidth = Float(width) - 2 * padding

        var y = padding
        if let picture {
            image = (padding + (innerWidth - picture.width) * alignment, y, picture.width, picture.height)
            y += picture.height + gap
        } else {
            image = nil
        }
        blocks = sets.map { set in
            defer { y += set.height }
            return Block(set: set, y: y)
        }
        let (w, h) = (Float(width) / Float(art.width), Float(height) / Float(art.height))
        content = ContentRect(x: (1 - w) * alignment, y: (1 - h) / 2, width: w, height: h)
    }
}
