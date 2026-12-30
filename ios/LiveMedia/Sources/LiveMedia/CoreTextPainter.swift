#if os(iOS)
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import LiveCore
import LiveMediaCore

/// 字と画像を絵に起こす。大きさと置き場所の計算は `TextPlan` にある。
struct CoreTextPainter: ArtworkPainter {
    private static let maxImageSide = 1_920
    private static let emojiSide = 256
    private static let maxAnimationBytes = 10_000_000

    let assets: any AssetResolver

    func paint(_ artwork: Artwork) -> PaintedPicture? {
        switch artwork {
        case .image(let assetId):
            return load(assetId).flatMap(Self.picture)
        case .text(let art): return paint(art)
        case .emoji(let text): return paintEmoji(text)
        case .solid(let color):
            return Canvas(4, 4)?.finish(.full) { context in
                context.setFillColor(CGColor.argb(color))
                context.fill([CGRect(x: 0, y: 0, width: 4, height: 4)])
            }
        }
    }

    func animation(assetId: String) -> (any AnimationFrames)? {
        guard let file = assets.resolve(assetId), let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= Self.maxAnimationBytes else { return nil }
        return ImageFrames(file)
    }

    private func load(_ assetId: String) -> CGImage? {
        guard let file = assets.resolve(assetId), let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return Self.image(source, 0, maxSide: Self.maxImageSide)
    }

    /// 撮った向きに合わせて立て、`maxSide` に収まる大きさで復号する。
    static func image(_ source: CGImageSource, _ index: Int, maxSide: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ] as [CFString: Any] as CFDictionary)
    }

    static func picture(_ image: CGImage) -> PaintedPicture? {
        Canvas(image.width, image.height)?.finish { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
    }

    private func paint(_ art: TextArt) -> PaintedPicture? {
        let image = art.imageAssetId.flatMap(load)
        guard let plan = TextPlan(art, imageSize: image.map { ($0.width, $0.height) }, set: { Paragraph($0)?.set }),
              let canvas = Canvas(plan.width, plan.height) else { return nil }
        let height = CGFloat(plan.height)
        return canvas.finish(plan.content) { context in
            if let color = art.style.backgroundColor {
                let radius = min(CGFloat(plan.cornerRadius), CGFloat(plan.width) / 2, height / 2)
                context.setFillColor(CGColor.argb(color))
                context.addPath(CGPath(
                    roundedRect: CGRect(x: 0, y: 0, width: CGFloat(plan.width), height: height), cornerWidth: radius, cornerHeight: radius, transform: nil
                ))
                context.fillPath()
            }
            if let image, let box = plan.image {
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(
                    x: CGFloat(box.x), y: height - CGFloat(box.y + box.height), width: CGFloat(box.width), height: CGFloat(box.height)
                ))
            }
            for block in plan.blocks {
                block.set.body.draw(context, art.style, top: height - CGFloat(block.y), plan)
            }
        }
    }

    private func paintEmoji(_ text: String) -> PaintedPicture? {
        let side = CGFloat(Self.emojiSide)
        let line = CTLineCreateWithAttributedString(Paragraph.words(text, size: side * 0.8, bold: false))
        return Canvas(Self.emojiSide, Self.emojiSide)?.finish { context in
            let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            context.textPosition = CGPoint(x: (side - bounds.width) / 2 - bounds.minX, y: (side - bounds.height) / 2 - bounds.minY)
            CTLineDraw(line, context)
        }
    }
}

/// 絵を描く先。青・緑・赤・透明度の順で、透明度を掛け終えた値になる。原点は左下。
struct Canvas {
    private let width, height: Int
    private let context: CGContext

    init?(_ width: Int, _ height: Int) {
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        self.width = width
        self.height = height
        self.context = context
    }

    func finish(_ content: ContentRect? = nil, _ draw: (CGContext) -> Void) -> PaintedPicture? {
        draw(context)
        guard let bytes = context.data else { return nil }
        return PaintedPicture(width: width, height: height, bgra: Data(bytes: bytes, count: width * height * 4), content: content)
    }
}

extension CGColor {
    /// `#AARRGGBB`。読めなければ白。
    static func argb(_ text: String) -> CGColor {
        let color = ArgbColor(text)
        return CGColor(
            srgbRed: CGFloat(color?.red ?? 1), green: CGFloat(color?.green ?? 1), blue: CGFloat(color?.blue ?? 1), alpha: CGFloat(color?.alpha ?? 1)
        )
    }
}

/// 折り返し終えた字のまとまり。
private struct Paragraph {
    private struct Line {
        var line: CTLine
        var width, ascent, height: CGFloat
    }

    private let lines: [Line]

    var set: TextPlan<Paragraph>.Set {
        .init(body: self, width: Float(lines.map(\.width).max() ?? 0), height: Float(lines.reduce(0) { $0 + $1.height }))
    }

    /// 入る行だけを残し、入らない分があれば最後の行の終わりを「…」にする。1行も入らなければ nil。
    init?(_ request: TextPlan<Paragraph>.Request) {
        let size = CGFloat(request.size)
        // `rest` は、その行の頭から段落の終わりまで。
        var found: [(line: Line, rest: String)] = []
        breaking: for part in request.text.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(part) as NSString
            let typesetter = CTTypesetterCreateWithAttributedString(Self.words(text as String, size: size, bold: request.bold))
            var at = 0
            repeat {
                // 入りきらないと分かるところまで組めば足りる。
                if found.count > request.maxLines { break breaking }
                let count = text.length == 0 ? 0 : max(1, CTTypesetterSuggestLineBreak(typesetter, at, Double(request.width)))
                found.append((
                    Self.measured(CTTypesetterCreateLine(typesetter, CFRange(location: at, length: count)), size: size), text.substring(from: at)
                ))
                at += count
            } while at < text.length
        }
        var left = CGFloat(request.maxHeight)
        let fitting = found.prefix(request.maxLines).prefix { left -= $0.line.height; return left >= 0 }
        guard let last = fitting.last else { return nil }
        lines = fitting.count == found.count
            ? fitting.map(\.line)
            : fitting.dropLast().map(\.line) + [Self.ended(last.rest, request) ?? last.line]
    }

    private static func ended(_ rest: String, _ request: TextPlan<Paragraph>.Request) -> Line? {
        func line(_ text: String) -> CTLine { CTLineCreateWithAttributedString(words(text, size: CGFloat(request.size), bold: request.bold)) }
        return CTLineCreateTruncatedLine(line(rest + "…"), Double(request.width), .end, line("…")).map { measured($0, size: CGFloat(request.size)) }
    }

    private static func measured(_ line: CTLine, size: CGFloat) -> Line {
        var (ascent, descent, leading): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading) - CTLineGetTrailingWhitespaceWidth(line)
        // 空の行も、1行ぶんの高さを取る。
        if ascent + descent == 0 { (ascent, descent) = (size * 0.88, size * 0.12) }
        return Line(line: line, width: CGFloat(width), ascent: ascent, height: (ascent + descent + leading).rounded(.up))
    }

    static func words(_ text: String, size: CGFloat, bold: Bool) -> CFAttributedString {
        let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, "ja" as CFString)
            ?? CTFontCreateWithName("HiraginoSans-W3" as CFString, size, nil)
        // 色は描くときに決める。縁取りと中身で、組み直さずに同じ行を使うため。
        return CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, [
            kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true,
        ] as [CFString: Any] as CFDictionary)
    }

    /// `top` は、いちばん上の行の上の端（左下が原点）。
    func draw(_ context: CGContext, _ style: TextStyle, top: CGFloat, _ plan: TextPlan<Paragraph>) {
        func write(_ mode: CGTextDrawingMode) {
            context.setTextDrawingMode(mode)
            var y = top
            for line in lines {
                let x = CGFloat(plan.left) + (CGFloat(plan.innerWidth) - line.width) * CGFloat(plan.alignment)
                context.textPosition = CGPoint(x: x, y: y - line.ascent)
                CTLineDraw(line.line, context)
                y -= line.height
            }
        }
        if let color = style.outlineColor {
            context.setLineWidth(CGFloat(plan.outline))
            context.setLineJoin(.round)
            context.setStrokeColor(CGColor.argb(color))
            write(.stroke)
        }
        context.setFillColor(CGColor.argb(style.color))
        write(.fill)
    }
}

/// 動く画像（F-25）。1コマずつ復号し、全部をメモリに置かない。
private final class ImageFrames: AnimationFrames, @unchecked Sendable {
    private static let maxSide = 1_024
    private let source: CGImageSource
    private let count: Int
    private var index = 0

    /// 動かない絵なら nil。
    init?(_ file: URL) {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(source) > 1 else { return nil }
        self.source = source
        count = CGImageSourceGetCount(source)
    }

    func next() -> (picture: PaintedPicture, delayMs: Int)? {
        guard let image = CoreTextPainter.image(source, index, maxSide: Self.maxSide),
              let picture = CoreTextPainter.picture(image) else { return nil }
        let delayMs = AnimationDelay.ms(seconds: delay())
        index = (index + 1) % count
        return (picture, delayMs)
    }

    private func delay() -> Double {
        let all = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let kinds: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
        ]
        for (dictionary, exact, rounded) in kinds {
            guard let values = all?[dictionary] as? [CFString: Any] else { continue }
            if let seconds = (values[exact] ?? values[rounded]) as? Double { return seconds }
        }
        return 0
    }
}
#endif
