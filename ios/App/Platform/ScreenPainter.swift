import CoreGraphics
import LiveApp
import LiveCore
import LiveMediaCore
import UIKit

/// QR・重ねるコメント・お絵描きを、映像に渡す絵にする。呼ばれるのは中身が変わったときだけ。
struct ScreenPainter: PicturePainter {
    func paint(_ request: PictureRequest) -> LayerPicture? {
        let (width, height) = (request.width, request.height)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        // 左上から数える。
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let size = CGSize(width: width, height: height)
        switch request.content {
        case .qr(let content, let color, let background):
            guard let code = QrPicture.make(content: content, color: color, background: background, side: min(width, height)) else { return nil }
            draw(code, in: context, size)
        case .strokes(let strokes): for stroke in strokes { draw(stroke, in: context, size, shortSide: CGFloat(request.shortSide)) }
        case .comments(let lines, let style): draw(lines, style, in: context, size, shortSide: CGFloat(request.shortSide))
        }
        guard let bytes = context.data else { return nil }
        return try? LayerPicture(width: width, height: height, bgra: Data(bytes: bytes, count: width * height * 4))
    }

    private func draw(_ code: CGImage, in context: CGContext, _ size: CGSize) {
        let side = min(size.width, size.height)
        context.interpolationQuality = .none
        context.saveGState()
        context.translateBy(x: (size.width - side) / 2, y: (size.height + side) / 2)
        context.scaleBy(x: 1, y: -1)
        context.draw(code, in: CGRect(x: 0, y: 0, width: side, height: side))
        context.restoreGState()
    }

    private func draw(_ stroke: Stroke, in context: CGContext, _ size: CGSize, shortSide: CGFloat) {
        guard stroke.points.count >= 2 else { return }
        func point(_ index: Int) -> CGPoint { CGPoint(x: CGFloat(stroke.points[index]) * size.width, y: CGFloat(stroke.points[index + 1]) * size.height) }
        context.setStrokeColor(.argb(stroke.color))
        context.setLineWidth(CGFloat(stroke.width) * shortSide)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.beginPath()
        context.move(to: point(0))
        // 点が1つだけでも、丸い点を残す。
        context.addLine(to: point(0))
        for index in stride(from: 2, to: stroke.points.count - 1, by: 2) { context.addLine(to: point(index)) }
        context.strokePath()
    }

    /// 新しいものを下に置き、上に入りきらない分は出さない。
    private func draw(_ lines: [CommentLine], _ style: TextStyle, in context: CGContext, _ size: CGSize, shortSide: CGFloat) {
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        let font = shortSide * CGFloat(style.size)
        let (padding, gap) = (font * 0.35, font * 0.25)
        var bottom = size.height
        for line in lines.reversed() {
            let text = text(line, style, font, filled: true)
            let room = CGSize(width: size.width - padding * 2, height: .greatestFiniteMagnitude)
            let used = text.boundingRect(with: room, options: [.usesLineFragmentOrigin], context: nil).integral.size
            let height = used.height + padding
            guard bottom - height >= 0 || bottom == size.height else { break }
            let box = CGRect(x: 0, y: bottom - height, width: min(used.width + padding * 2, size.width), height: height)
            if let background = line.isSupport ? "#FFFFC757" : style.backgroundColor {
                context.setFillColor(.argb(background))
                context.addPath(CGPath(roundedRect: box, cornerWidth: min(font * 0.35, height / 2), cornerHeight: min(font * 0.35, height / 2), transform: nil))
                context.fillPath()
            }
            let place = CGRect(x: padding, y: box.minY + padding / 2, width: room.width, height: used.height)
            if style.outlineColor != nil, !line.isSupport { self.text(line, style, font, filled: false).draw(with: place, options: [.usesLineFragmentOrigin], context: nil) }
            text.draw(with: place, options: [.usesLineFragmentOrigin], context: nil)
            bottom -= height + gap
            if bottom <= 0 { break }
        }
    }

    /// `filled` でなければ、ふちだけ。
    private func text(_ line: CommentLine, _ style: TextStyle, _ size: CGFloat, filled: Bool) -> NSAttributedString {
        let main = line.isSupport ? "#FF111111" : style.color
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        func part(_ text: String, bold: Bool, color: String) -> NSAttributedString {
            var values: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: size, weight: bold ? .bold : .medium), .paragraphStyle: paragraph,
                .foregroundColor: UIColor(cgColor: .argb(color)),
            ]
            if !filled {
                values[.strokeWidth] = 16
                values[.strokeColor] = UIColor(cgColor: .argb(style.outlineColor ?? "#FF000000"))
            }
            return NSAttributedString(string: text, attributes: values)
        }
        let whole = NSMutableAttributedString()
        if let author = line.author { whole.append(part("\(author)  ", bold: true, color: line.isSupport ? main : "#FF74DDD6")) }
        if let headline = line.headline { whole.append(part("\(headline)  ", bold: true, color: main)) }
        whole.append(part(line.text, bold: style.bold, color: main))
        return whole
    }
}
