#if os(iOS)
@preconcurrency import CoreVideo
import Foundation
import LiveMediaCore
import LiveMediaParts
@preconcurrency import Metal

/// 場面を1回の描画でまとめて合成する。映像の画素は CPU に戻さない。
///
/// `render`・`read` は1つの列から呼ばれる。顔の補正があるときだけ、下ごしらえの置き場（`MetalFaces`）を持つ。
final class MetalRenderer: VideoRenderer, @unchecked Sendable {
    /// 描いている2枚・符号化を待つ数枚・画面・待機の絵。これを超えて溜まるなら、捨てる方が遅れない。
    private static let maxTargets = 8

    private let gear = MetalGear()
    /// 顔の網・塗る場所・飾りの絵の置き場。
    private let faceDirectory: URL?
    // ここから下は `render` を呼ぶ列だけで触る。
    private var pool: (width: Int, height: Int, pool: CVPixelBufferPool)?
    private var faces: MetalFaces?

    /// 顔の補正の置き場を持っているか。
    var holdsFaces: Bool { faces != nil }

    init(faceDirectory: URL? = nil) { self.faceDirectory = faceDirectory }

    func makeImage(_ picture: PaintedPicture) -> (any MediaImage)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: MetalGear.canvas, width: picture.width, height: picture.height, mipmapped: false
        )
        descriptor.usage = .shaderRead
        guard picture.width > 0, picture.height > 0, picture.bgra.count >= picture.width * picture.height * 4,
              let texture = gear?.device.makeTexture(descriptor: descriptor) else { return nil }
        picture.bgra.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, picture.width, picture.height), mipmapLevel: 0, withBytes: bytes.baseAddress!,
                bytesPerRow: picture.width * 4
            )
        }
        return TextureImage(texture)
    }

    func render(_ job: RenderJob, done: @escaping @Sendable (RenderResult) -> Void) {
        guard let gear else { return done(.failed) }
        // 使わなくなったら、置き場をすぐ返す。
        if !job.usesFaces { faces = nil }
        if job.color?.filter == nil, !job.isComparison { gear.dropCube() }
        let target: CVPixelBuffer
        switch nextTarget(job.width, job.height) {
        case .success(let buffer): target = buffer
        case .failure(let error): return done(error.status == kCVReturnWouldExceedAllocationThreshold ? .busy : .failed)
        }
        guard let output = gear.texture(target, 0, MetalGear.canvas), let commands = gear.queue.makeCommandBuffer() else { return done(.failed) }
        var owners: [AnyObject] = [output.owner]
        do {
            try encode(job, gear, commands, output.texture, &owners)
        } catch {
            return done(.failed)
        }
        let image = PixelImage(target)
        gear.commit(commands, owners) { buffer in
            if buffer.status == .completed {
                return done(.image(image, ms: Float(max(0, buffer.gpuEndTime - buffer.gpuStartTime) * 1_000)))
            }
            // 裏に回った直後は、OS が GPU の仕事を断る。壊れたのではない。
            let refused = (buffer.error as? MTLCommandBufferError)?.code == .notPermitted
            done(refused ? .suspended : .failed)
        }
    }

    func read(_ job: SheetJob, done: @escaping @Sendable ([UInt8]?) -> Void) {
        guard let gear, let faces = try? deskForFaces(gear), let commands = gear.queue.makeCommandBuffer(),
              let source = try? gear.source(job.image), let out = try? faces.read(job, source, commands) else { return done(nil) }
        gear.commit(commands, source.owners) { buffer in
            done(buffer.status == .completed ? [UInt8](UnsafeRawBufferPointer(start: out.contents(), count: out.length)) : nil)
        }
    }

    private func deskForFaces(_ gear: MetalGear) throws -> MetalFaces {
        if let faces { return faces }
        guard let faceDirectory else { throw GpuUnavailable() }
        let made = try MetalFaces(gear, faceDirectory)
        faces = made
        return made
    }

    private func encode(
        _ job: RenderJob, _ gear: MetalGear, _ commands: any MTLCommandBuffer, _ output: any MTLTexture, _ owners: inout [AnyObject]
    ) throws {
        var items: [(item: DrawItem, source: GpuSource, color: ColorStage?)] = []
        for item in job.items {
            let source = try gear.source(item.image)
            owners += source.owners
            items.append((item, source, item.isVideo ? job.color : nil))
        }
        for i in items.indices {
            guard let drawing = items[i].item.face else { continue }
            let (item, source, color) = items[i]
            // 用意できなければ、顔の補正だけをあきらめて配信を続ける。
            guard let faces = try? deskForFaces(gear), (try? faces.prepare(commands, drawing, source)) != nil else {
                items[i].item.face = nil
                continue
            }
            // 枠からはみ出させられない所は、顔まで描き終えた1枚を先に作り、それを映像として貼る。
            guard let size = drawing.window else { continue }
            let window = try faces.window(size)
            try gear.pass(commands, into: [window], clear: MTLClearColorMake(0, 0, 0, 1)) { encoder in
                let whole = DrawUniforms(position: .fullscreen, uv: item.uv, color: color, yuv: source.yuv)
                try gear.video(encoder, whole, source, color, isRounded: false, blends: false)
                try faces.draw(encoder, drawing, source, color)
            }
            items[i].item.uv = .identity
            items[i].item.face = nil
            items[i].source = GpuSource(textures: [window], owners: [])
            items[i].color = nil
        }
        try gear.pass(commands, into: [output], clear: MTLClearColorMake(0, 0, 0, 1)) { encoder in
            for (item, source, color) in items {
                let draw = DrawUniforms(item, color: color, yuv: source.yuv)
                guard item.isVideo else {
                    var shading = Shading(.picture)
                    shading.blends = true
                    try gear.quad(encoder, shading, draw, source)
                    continue
                }
                try gear.video(encoder, draw, source, color, isRounded: item.cornerRadius > 0, blends: item.opacity < 1)
                if let drawing = item.face { try faces?.draw(encoder, drawing, source, color) }
            }
        }
    }

    private func nextTarget(_ width: Int, _ height: Int) -> Result<CVPixelBuffer, StatusError> {
        if pool == nil || pool!.width != width || pool!.height != height {
            var made: CVPixelBufferPool?
            let status = CVPixelBufferPoolCreate(
                kCFAllocatorDefault, nil, PixelImage.attributes(kCVPixelFormatType_32BGRA, width: width, height: height) as CFDictionary, &made
            )
            guard status == kCVReturnSuccess, let made else { return .failure(StatusError(status: status)) }
            pool = (width, height, made)
        }
        var buffer: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey as String: Self.maxTargets] as CFDictionary
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(kCFAllocatorDefault, pool!.pool, limit, &buffer)
        guard status == kCVReturnSuccess, let buffer else { return .failure(StatusError(status: status)) }
        // 画面と符号化器が、同じ色として読むように。
        for (key, value) in [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
        ] {
            CVBufferSetAttachment(buffer, key, value, .shouldPropagate)
        }
        return .success(buffer)
    }
}

/// 字と画像を起こした絵。
final class TextureImage: MediaImage, @unchecked Sendable {
    let texture: any MTLTexture
    var width: Int { texture.width }
    var height: Int { texture.height }

    init(_ texture: any MTLTexture) { self.texture = texture }
}
#endif
