import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import LiveCore
import LiveFace
import Testing
import UIKit
@testable import LiveMedia
@testable import LiveMediaCore
@testable import LiveMediaParts

/// 作り物の顔の絵に、アプリと同じ道すじ（LiteRT → 追跡 → Metal）で補正をかけ、Android の出来上がりと同じ所の色を比べる。
/// 出来上がりの絵は `ios/App/build/out/face/` に残す。
@Suite(.serialized)
struct FaceLookTests {
    private struct Sample: Decodable {
        struct Case: Decodable {
            var image, look: String
            var settings: EffectSettings
            /// 中心の x・y と幅。
            var faces: [[Float]]
            /// 位置の x・y と、まわり 5x5 画素の平均の赤・緑・青。
            var colors: [[Float]]
        }

        var cases: [Case]
    }

    private static let root = (0..<5).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    private static let assets = root.appending(path: "android/media/src/main/resources/app/livecaster/media/face")
    private static let images = root.appending(path: "android/media/src/test/resources/face")
    private static let out = root.appending(path: "ios/App/build/out/face")
    private static let cases = try! JSONDecoder().decode(Sample.self, from: Data(contentsOf: root.appending(path: "testdata/face/drawn.json"))).cases

    @Test func 補正した顔の色がAndroidと同じ() throws {
        try #require(Self.cases.count > 10)
        for (name, looks) in Dictionary(grouping: Self.cases, by: \.image).sorted(by: { $0.key < $1.key }) {
            let image = try Bitmap(Self.images.appending(path: "\(name).jpg"))
            let lab = FaceLab(Self.assets)
            let source = try #require(lab.texture(image))
            let shape = SourceShape(width: image.width, height: image.height)
            let faces = lab.settle(source, shape)
            let wanted = try #require(looks.first).faces
            #expect(faces.count == wanted.count, "\(name)")
            for (face, expected) in zip(faces, wanted) {
                let off = max(abs(face.center.x - expected[0]), abs(face.center.y - expected[1]), abs(face.size - expected[2])) / expected[2]
                print("\(name) 顔の位置と大きさの差: \(off * 100)%")
                #expect(off < 0.015, "\(name)")
            }
            for look in looks {
                let made = try lab.render(source, shape, faces, look.settings, image.width, image.height)
                try made.save(Self.out, "\(name)-\(look.look)")
                let differences = look.colors.map { color in
                    zip(made.around(Int(color[0]), Int(color[1])), color[2...]).map { abs($0 - $1) }.max()!
                }
                let mean = differences.reduce(0, +) / Float(differences.count)
                let worst = differences.enumerated().max { $0.element < $1.element }!
                print("\(name) \(look.look) 色の差: 平均 \(mean)、最大 \(worst.element)（\(look.colors[worst.offset])）")
                #expect(mean < 1 && worst.element < 8, "\(name) \(look.look)")
            }
        }
    }

    /// カメラが届ける形（明るさと色差・横に寝た・左右が逆）でも、立てた絵と同じ見た目になる。
    @Test func カメラの形で届いても同じ見た目になる() throws {
        let upright = try Bitmap(Self.images.appending(path: "front.jpg"))
        let settings = try #require(Self.cases.first { $0.image == "turned" }).settings
        let expected = try {
            let lab = FaceLab(Self.assets)
            let source = try #require(lab.texture(upright))
            let shape = SourceShape(width: upright.width, height: upright.height)
            return try lab.render(source, shape, lab.settle(source, shape), settings, upright.width, upright.height)
        }()
        for (rotation, mirrored) in [(90, false), (90, true), (270, true)] {
            let shape = SourceShape(width: upright.height, height: upright.width, rotationDeg: rotation, mirrored: mirrored)
            let source = try upright.camera(shape)
            let lab = FaceLab(Self.assets)
            let made = try lab.render(source, shape, lab.settle(source, shape), settings, upright.width, upright.height)
            try made.save(Self.out, "camera-\(rotation)-\(mirrored)")
            let differences = stride(from: 200, to: 1_000, by: 10).flatMap { y in
                stride(from: 60, to: 660, by: 10).map { x in zip(made.at(x, y), expected.at(x, y)).map { abs($0 - $1) }.max()! }
            }
            let mean = differences.reduce(0, +) / Float(differences.count)
            print("\(rotation)度 反転 \(mirrored) 色の差の平均: \(mean)")
            #expect(mean < 2.5, "\(rotation) \(mirrored)")
        }
    }

    /// 小窓の顔にもかかり、枠と丸い角の外へはみ出さない。使わなくなったら GPU の置き場を返す。
    @Test func 小窓の中に収まり_使わなければ置き場を持たない() throws {
        let image = try Bitmap(Self.images.appending(path: "front.jpg"))
        let lab = FaceLab(Self.assets)
        #expect(!lab.renderer.holdsFaces)
        let source = try #require(lab.texture(image))
        let shape = SourceShape(width: image.width, height: image.height)
        let faces = lab.settle(source, shape)
        #expect(lab.renderer.holdsFaces)
        let frame = Frame(x: 0.5, y: 0.5, width: 0.45, height: 0.45)
        let plain = try lab.render(source, shape, faces, EffectSettings(), 720, 1_280, frame: frame, radius: 100, usesFaces: true)
        let settings = EffectSettings {
            $0.shape.slim = 1
            $0.accessory = "cat"
            $0.makeup = Makeup("crimson")
        }
        let made = try lab.render(source, shape, faces, settings, 720, 1_280, frame: frame, radius: 100, usesFaces: true)
        try made.save(Self.out, "inset")
        var (inside, outside): (Float, Float) = (0, 0)
        for y in stride(from: 0, to: 1_280, by: 4) {
            for x in stride(from: 0, to: 720, by: 4) {
                let d = zip(made.at(x, y), plain.at(x, y)).map { abs($0 - $1) }.max()!
                // 枠と、丸い角の内側。
                let (dx, dy) = (max(abs(Float(x) - 522) - 62, 0), max(abs(Float(y) - 928) - 188, 0))
                if dx * dx + dy * dy > 101 * 101 { outside = max(outside, d) } else { inside = max(inside, d) }
            }
        }
        #expect(inside > 60 && outside == 0, "内 \(inside) 外 \(outside)")
        _ = try lab.render(source, shape, [], EffectSettings(), 720, 1_280)
        #expect(!lab.renderer.holdsFaces)
    }

    @Test func モデルが無ければ投げる() {
        #expect(throws: (any Error).self) { try LiteRtNets(directory: Self.out.appending(path: "nothing")) }
    }
}

/// 絵1枚。左上から、青・緑・赤・透明度。
private struct Bitmap {
    var width: Int
    var height: Int
    var bgra: [UInt8]

    init(_ width: Int, _ height: Int, _ bgra: [UInt8]) { (self.width, self.height, self.bgra) = (width, height, bgra) }

    init(_ file: URL) throws {
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        (width, height) = (image.width, image.height)
        bgra = [UInt8](repeating: 0, count: width * height * 4)
        try bgra.withUnsafeMutableBytes { bytes in
            // 色を変えずに写す。
            let context = try #require(Self.context(bytes, width, height, image.colorSpace))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    init(_ image: any MediaImage) throws {
        let buffer = try #require(image as? PixelImage).buffer
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        (width, height) = (image.width, image.height)
        bgra = []
        for y in 0..<height { bgra += UnsafeRawBufferPointer(start: base + y * CVPixelBufferGetBytesPerRow(buffer), count: width * 4) }
    }

    private static func context(_ bytes: UnsafeMutableRawBufferPointer, _ width: Int, _ height: Int, _ space: CGColorSpace?) -> CGContext? {
        CGContext(
            data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
    }

    /// 赤・緑・青（0〜255）。
    func at(_ x: Int, _ y: Int) -> [Float] { [2, 1, 0].map { Float(bgra[(y * width + x) * 4 + $0]) } }

    func around(_ x: Int, _ y: Int) -> [Float] {
        var sum: [Float] = [0, 0, 0]
        for dy in -2...2 { for dx in -2...2 { sum = zip(sum, at(x + dx, y + dy)).map(+) } }
        return sum.map { $0 / 25 }
    }

    func save(_ directory: URL, _ name: String) throws {
        var copy = bgra
        let image = try copy.withUnsafeMutableBytes { bytes in try #require(Self.context(bytes, width, height, nil)?.makeImage()) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try #require(UIImage(cgImage: image).pngData()).write(to: directory.appending(path: "\(name).png"))
    }

    /// 立てて反転するとこの絵になる、カメラの形の絵。
    func camera(_ shape: SourceShape) throws -> PixelImage {
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, shape.width, shape.height, format, PixelImage.attributes(format) as CFDictionary, &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
        let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1)).assumingMemoryBound(to: UInt8.self)
        let (lumaRow, chromaRow) = (CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), CVPixelBufferGetBytesPerRowOfPlane(buffer, 1))
        let back = Geometry.crop(shape, layerW: Float(width), layerH: Float(height)).inverse
        for y in 0..<shape.height {
            for x in 0..<shape.width {
                let p = back.map((Float(x) + 0.5) / Float(shape.width), (Float(y) + 0.5) / Float(shape.height))
                let c = at(min(max(Int(p.x * Float(width)), 0), width - 1), min(max(Int(p.y * Float(height)), 0), height - 1))
                let l = 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
                luma[y * lumaRow + x] = UInt8(min(max(l.rounded(), 0), 255))
                guard x % 2 == 0, y % 2 == 0 else { continue }
                chroma[y / 2 * chromaRow + x] = UInt8(min(max(((c[2] - l) / 1.8556 + 127.5).rounded(), 0), 255))
                chroma[y / 2 * chromaRow + x + 1] = UInt8(min(max(((c[0] - l) / 1.5748 + 127.5).rounded(), 0), 255))
            }
        }
        return PixelImage(buffer)
    }
}

/// 止まった絵1枚に、アプリと同じ部品で補正をかける。
private final class FaceLab {
    let renderer: MetalRenderer
    private let queue = Later()
    private let scout: FaceScout
    private let mesh: FaceMesh
    private var budget = FaceBudget()

    init(_ assets: URL) {
        renderer = MetalRenderer(faceDirectory: assets)
        let parts = FaceParts(directory: assets, queue: queue) { try LiteRtNets(directory: $0) }
        scout = FaceScout(parts, renderer: Waiting(renderer), queue: queue)
        mesh = scout.mesh!
    }

    func texture(_ image: Bitmap) -> (any MediaImage)? {
        renderer.makeImage(PaintedPicture(width: image.width, height: image.height, bgra: Data(image.bgra)))
    }

    /// 追跡が落ち着くまで見せる。
    func settle(_ image: any MediaImage, _ shape: SourceShape) -> [FaceView] {
        var faces: [FaceView] = []
        for i in 0..<24 {
            faces = scout.look(image, shape, .front, atNs: Int64(i) * 33_333_333 + 1, perSec: 15)
            queue.drain()
        }
        return faces
    }

    func render(
        _ image: any MediaImage, _ shape: SourceShape, _ faces: [FaceView], _ settings: EffectSettings, _ width: Int, _ height: Int,
        frame: Frame = .full, radius: Float = 0, usesFaces: Bool? = nil
    ) throws -> Bitmap {
        let quality = QualityState(
            thermalLevel: .normal, resolution: .p1080, fps: 30, videoBitrateKbps: 6_000, widgetFps: 15, beauty: .full, preview: .full
        )
        let (w, h) = (frame.width * Float(width), frame.height * Float(height))
        var item = DrawItem(
            image: image, position: Geometry.placement(frame, canvasW: width, canvasH: height), uv: Geometry.crop(shape, layerW: w, layerH: h),
            opacity: 1, isVideo: true, width: w, height: h, cornerRadius: radius
        )
        let look = budget.next(settings, quality, nowMs: 0)
        if let look, !faces.isEmpty { item.face = FaceDrawing(look, faces, on: item, shape: shape, mesh: mesh, canvasW: width, canvasH: height) }
        let job = RenderJob(items: [item], color: ColorStage(settings), usesFaces: usesFaces ?? (look != nil), width: width, height: height)
        let wait = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: RenderResult?
        renderer.render(job) {
            result = $0
            wait.signal()
        }
        wait.wait()
        guard case .image(let made, _) = result else { throw GpuUnavailable() }
        return try Bitmap(made)
    }

    /// 頼まれた仕事を貯めて、`drain` で順に動かす。
    private final class Later: WorkQueue, @unchecked Sendable {
        private var works: [@Sendable () -> Void] = []
        let nowNs: Int64 = 0

        func post(_ work: @escaping @Sendable () -> Void) { works.append(work) }

        func post(afterNs: Int64, _ work: @escaping @Sendable () -> Void) -> WorkTicket { WorkTicket() }

        func drain() { while !works.isEmpty { works.removeFirst()() } }
    }

    /// 顔を探す用の絵を、届くまで待つ。
    private final class Waiting: VideoRenderer, @unchecked Sendable {
        private let real: MetalRenderer
        init(_ real: MetalRenderer) { self.real = real }

        func makeImage(_ picture: PaintedPicture) -> (any MediaImage)? { real.makeImage(picture) }
        func render(_ job: RenderJob, done: @escaping @Sendable (RenderResult) -> Void) { real.render(job, done: done) }

        func read(_ job: SheetJob, done: @escaping @Sendable ([UInt8]?) -> Void) {
            let wait = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var pixels: [UInt8]?
            real.read(job) {
                pixels = $0
                wait.signal()
            }
            wait.wait()
            done(pixels)
        }
    }
}
