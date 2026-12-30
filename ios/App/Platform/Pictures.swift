import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 画像の読み書き。大きい写真をそのまま広げないように、読むときに縮める。
enum Pictures {
    struct Importable: Sendable {
        let data: Data
        let fileExtension: String
        let isAnimated: Bool
    }

    static func read(_ file: URL) async -> Data? { try? Data(contentsOf: file, options: .mappedIfSafe) }

    static func bytes(_ file: URL) -> Int64 {
        Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    /// 画面に出す大きさまで縮めたもの。
    static func small(_ file: URL, pixels: Int) async -> sending CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return image(source, maxSide: pixels)
    }

    /// 幅÷高さ。写真の向きの印も見る。
    static func ratio(_ file: URL) async -> Float? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let size = size(source), size.height > 0 else { return nil }
        return Float(size.width / size.height)
    }

    /// 場面に貼れる形にする。動く画像は、動きを失わないようにそのまま持つ。
    static func importable(_ data: Data, maxSide: Int) async -> Importable? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let type = (CGImageSourceGetType(source) as String?).flatMap(UTType.init) ?? .data
        // HEIC の連写も2枚以上になるが、動く画像ではない。
        if CGImageSourceGetCount(source) > 1, [.gif, .webP, .png].contains(type) {
            return Importable(data: data, fileExtension: type.preferredFilenameExtension ?? "gif", isAnimated: true)
        }
        guard let image = image(source, maxSide: maxSide) else { return nil }
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        guard let encoded = encode(image, opaque ? .jpeg : .png, quality: 0.9) else { return nil }
        return Importable(data: encoded, fileExtension: opaque ? "jpg" : "png", isAnimated: false)
    }

    /// YouTube のサムネイル。1280×720 に、はみ出す分を切って収める。2MB を超えたら画質を下げる。
    static func thumbnail(_ data: Data) async -> Data? {
        let (width, height) = (1_280, 720)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let picture = image(source, maxSide: 2_560),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return nil }
        let scale = max(CGFloat(width) / CGFloat(picture.width), CGFloat(height) / CGFloat(picture.height))
        let size = CGSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(picture, in: CGRect(origin: CGPoint(x: (CGFloat(width) - size.width) / 2, y: (CGFloat(height) - size.height) / 2), size: size))
        guard let drawn = context.makeImage() else { return nil }
        for quality in [0.9, 0.75, 0.55, 0.35] {
            if let jpeg = encode(drawn, .jpeg, quality: quality), jpeg.count <= 2_000_000 { return jpeg }
        }
        return nil
    }

    private static func size(_ source: CGImageSource) -> CGSize? {
        guard let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = values[kCGImagePropertyPixelWidth] as? Double, let height = values[kCGImagePropertyPixelHeight] as? Double
        else { return nil }
        // 5〜8 は、横倒しで撮った印。
        let turned = (values[kCGImagePropertyOrientation] as? Int).map { (5...8).contains($0) } ?? false
        return turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    private static func image(_ source: CGImageSource, maxSide: Int) -> CGImage? {
        guard let size = size(source) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxSide, Int(max(size.width, size.height))),
        ] as CFDictionary)
    }

    private static func encode(_ image: CGImage, _ type: UTType, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }
}

/// QR コードの絵。見取り図と、配信に出す絵で同じものを使う。
enum QrPicture {
    /// 読み取りに要る、まわりの余白の升の数。
    private static let quiet = 4

    /// 1辺が `side` 画素に近い、升目がちょうど割り切れる大きさの絵。色は `#AARRGGBB`。
    static func make(content: String, color: String, background: String, side: Int = 640) -> CGImage? {
        guard !content.isEmpty, let cells = cells(content) else { return nil }
        let scale = max(side / (cells.size + quiet * 2), 1)
        let whole = (cells.size + quiet * 2) * scale
        guard let context = CGContext(
            data: nil, width: whole, height: whole, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.setFillColor(CGColor.argb(background))
        context.fill(CGRect(x: 0, y: 0, width: whole, height: whole))
        context.setFillColor(CGColor.argb(color))
        for y in 0..<cells.size {
            for x in 0..<cells.size where cells.dark[y * cells.size + x] {
                // CoreGraphics は下から上に数える。
                context.fill(CGRect(x: (x + quiet) * scale, y: whole - (y + quiet + 1) * scale, width: scale, height: scale))
            }
        }
        return context.makeImage()
    }

    /// OS の作る絵を1升1画素で読み、余白を除いた升目にする。
    private static func cells(_ content: String) -> (size: Int, dark: [Bool])? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        let (width, height) = (Int(extent.width), Int(extent.height))
        guard width > 0, height > 0, let image = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: extent) else { return nil }
        var gray = [UInt8](repeating: 255, count: width * height)
        let drawn = gray.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let dark = gray.indices.filter { gray[$0] < 128 }
        guard let left = dark.map({ $0 % width }).min(), let right = dark.map({ $0 % width }).max(), let first = dark.first else { return nil }
        let (top, size) = (first / width, right - left + 1)
        guard top + size <= height else { return nil }
        return (size, (0..<size * size).map { gray[(top + $0 / size) * width + left + $0 % size] < 128 })
    }
}

extension CGColor {
    /// `#AARRGGBB`。
    static func argb(_ text: String) -> CGColor {
        let value = UInt32(text.dropFirst(), radix: 16) ?? 0xFFFF_FFFF
        func part(_ shift: UInt32) -> CGFloat { CGFloat(value >> shift & 0xFF) / 255 }
        return CGColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: part(24))
    }
}
