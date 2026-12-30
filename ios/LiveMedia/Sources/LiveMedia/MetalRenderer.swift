#if os(iOS)
@preconcurrency import CoreVideo
import LiveMediaCore
import LiveMediaParts
@preconcurrency import Metal

/// 場面を1回の描画でまとめて合成する。画素は CPU に戻さない。
///
/// `render` は1つの列から呼ばれる。美肌があるときだけ、縮めた下ごしらえを1枚足す。
final class MetalRenderer: VideoRenderer, @unchecked Sendable {
    private struct Key: Hashable {
        enum Kind: String { case beauty = "beautyFragment", video = "videoFragment", picture = "pictureFragment" }

        var kind: Kind
        var isYuv = false
        var hasBeauty = false
        var hasColor = false
        var isRounded = false
        var hasInnerRing = false
        /// 下の絵が透けるか。透けない映像は重ねる計算を外す。
        var blends = false
    }

    /// GPU が読む絵1枚ぶん。`owners` は、GPU が読み終わるまで放してはいけないもの。
    private struct Source {
        var textures: [any MTLTexture]
        var yuv: YuvLayout?
        var owners: [AnyObject]
    }

    /// GPU が読み終わるまで、持ち主を預かる。
    ///
    /// 絵の持ち主は、放されるときに `cache` を触る。映像を作り直すと描画が先に消えるので、最後の1枚まで `cache` も預かる。
    private final class Held: @unchecked Sendable {
        private var owners: [AnyObject]
        private let cache: CVMetalTextureCache

        init(_ owners: [AnyObject], _ cache: CVMetalTextureCache) { (self.owners, self.cache) = (owners, cache) }

        deinit { withExtendedLifetime(cache) { owners = [] } }
    }

    private struct Kit {
        let device: any MTLDevice
        let queue: any MTLCommandQueue
        let library: any MTLLibrary
        let cache: CVMetalTextureCache
    }

    private static let format = MTLPixelFormat.bgra8Unorm
    /// 描いている2枚・符号化を待つ数枚・画面・待機の絵。これを超えて溜まるなら、捨てる方が遅れない。
    private static let maxTargets = 8

    private let kit: Kit?
    // ここから下は `render` を呼ぶ列だけで触る。
    private var pipelines: [Key: any MTLRenderPipelineState] = [:]
    private var pool: (width: Int, height: Int, pool: CVPixelBufferPool)?
    private var smooth: (any MTLTexture)?

    init() { kit = Self.open() }

    private static func open() -> Kit? {
        var cache: CVMetalTextureCache?
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeDefaultLibrary(bundle: .module),
              CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess, let cache else { return nil }
        return Kit(device: device, queue: queue, library: library, cache: cache)
    }

    func makeImage(_ picture: PaintedPicture) -> (any MediaImage)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.format, width: picture.width, height: picture.height, mipmapped: false
        )
        descriptor.usage = .shaderRead
        guard picture.width > 0, picture.height > 0, picture.bgra.count >= picture.width * picture.height * 4,
              let texture = kit?.device.makeTexture(descriptor: descriptor) else { return nil }
        picture.bgra.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, picture.width, picture.height), mipmapLevel: 0, withBytes: bytes.baseAddress!,
                bytesPerRow: picture.width * 4
            )
        }
        return TextureImage(texture)
    }

    func render(_ job: RenderJob, done: @escaping @Sendable (RenderResult) -> Void) {
        guard let kit else { return done(.failed) }
        let target: CVPixelBuffer
        switch nextTarget(job.width, job.height) {
        case .success(let buffer): target = buffer
        case .failure(let error): return done(error.status == kCVReturnWouldExceedAllocationThreshold ? .busy : .failed)
        }
        guard let output = texture(kit, target, 0, Self.format), let commands = kit.queue.makeCommandBuffer() else { return done(.failed) }
        var owners: [AnyObject] = [output.owner]
        do {
            try encode(job, kit, commands, output.texture, &owners)
        } catch {
            return done(.failed)
        }
        let image = PixelImage(target)
        let held = Held(owners, kit.cache)
        commands.addCompletedHandler { buffer in
            withExtendedLifetime(held) {}
            if buffer.status == .completed {
                return done(.image(image, ms: Float(max(0, buffer.gpuEndTime - buffer.gpuStartTime) * 1_000)))
            }
            // 裏に回った直後は、OS が GPU の仕事を断る。壊れたのではない。
            let refused = (buffer.error as? MTLCommandBufferError)?.code == .notPermitted
            done(refused ? .suspended : .failed)
        }
        commands.commit()
        CVMetalTextureCacheFlush(kit.cache, 0)
    }

    private struct Unavailable: Error {}

    private func encode(
        _ job: RenderJob, _ kit: Kit, _ commands: any MTLCommandBuffer, _ output: any MTLTexture, _ owners: inout [AnyObject]
    ) throws {
        var sources: [Source] = []
        for item in job.items {
            let source = try source(item.image, kit)
            owners += source.owners
            sources.append(source)
        }
        // 下ごしらえは、美肌を掛ける1枚だけ。
        for (item, source) in zip(job.items, sources) {
            guard let beauty = item.beauty, let size = item.smoothingSize(canvasW: job.width, canvasH: job.height) else { continue }
            let small = try smoothTexture(kit, size.width, size.height)
            var draw = DrawUniforms(smoothing: item, width: size.width, height: size.height, yuv: source.yuv)
            let key = Key(kind: .beauty, isYuv: source.yuv != nil, hasInnerRing: beauty.taps > 8)
            try pass(commands, into: small, clears: false) { encoder in
                encoder.setRenderPipelineState(try pipeline(key, kit))
                quad(encoder, &draw, source.textures)
            }
            break
        }
        try pass(commands, into: output, clears: true) { encoder in
            for (item, source) in zip(job.items, sources) {
                let color = item.isVideo ? job.color : nil
                var key = Key(kind: item.isVideo ? .video : .picture, blends: true)
                if item.isVideo {
                    key.isYuv = source.yuv != nil
                    key.hasBeauty = item.beauty != nil
                    key.hasColor = color != nil
                    key.isRounded = item.cornerRadius > 0
                    key.blends = item.opacity < 1 || key.isRounded
                }
                var draw = DrawUniforms(item, color: color, yuv: source.yuv)
                encoder.setRenderPipelineState(try pipeline(key, kit))
                quad(encoder, &draw, source.textures + (item.beauty == nil ? [] : [smooth].compactMap(\.self)))
            }
        }
    }

    private func pass(_ commands: any MTLCommandBuffer, into target: any MTLTexture, clears: Bool, _ draw: (any MTLRenderCommandEncoder) throws -> Void) throws {
        let descriptor = MTLRenderPassDescriptor()
        let attachment = descriptor.colorAttachments[0]!
        attachment.texture = target
        attachment.loadAction = clears ? .clear : .dontCare
        attachment.clearColor = MTLClearColorMake(0, 0, 0, 1)
        attachment.storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor) else { throw Unavailable() }
        defer { encoder.endEncoding() }
        try draw(encoder)
    }

    /// 四角を1つ描く。`textures` は明るさ・色差・美肌の順。足りない分は1枚目で埋める（計算ごと外してあるので、読まれない）。
    private func quad(_ encoder: any MTLRenderCommandEncoder, _ draw: inout DrawUniforms, _ textures: [any MTLTexture]) {
        let size = MemoryLayout<DrawUniforms>.stride
        encoder.setVertexBytes(&draw, length: size, index: 0)
        encoder.setFragmentBytes(&draw, length: size, index: 0)
        let isYuv = textures.count > 1 && textures[1].pixelFormat == .rg8Unorm
        encoder.setFragmentTexture(textures[0], index: 0)
        encoder.setFragmentTexture(isYuv ? textures[1] : textures[0], index: 1)
        encoder.setFragmentTexture(textures.count > (isYuv ? 2 : 1) ? textures.last : textures[0], index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    // MARK: - 部品

    private func pipeline(_ key: Key, _ kit: Kit) throws -> any MTLRenderPipelineState {
        if let kept = pipelines[key] { return kept }
        let constants = MTLFunctionConstantValues()
        // 番号は `Compose.metal` の function_constant と同じ。
        for (index, flag) in [key.isYuv, key.hasBeauty, key.hasColor, key.isRounded, key.hasInnerRing].enumerated() {
            var value = flag
            constants.setConstantValue(&value, type: .bool, index: index)
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = kit.library.makeFunction(name: "quadVertex")
        descriptor.fragmentFunction = try kit.library.makeFunction(name: key.kind.rawValue, constantValues: constants)
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = Self.format
        if key.blends {
            // どの絵も、透明度を掛け終えた色で書く。
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        let made = try kit.device.makeRenderPipelineState(descriptor: descriptor)
        pipelines[key] = made
        return made
    }

    private func smoothTexture(_ kit: Kit, _ width: Int, _ height: Int) throws -> any MTLTexture {
        if let smooth, smooth.width == width, smooth.height == height { return smooth }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .private
        guard let made = kit.device.makeTexture(descriptor: descriptor) else { throw Unavailable() }
        smooth = made
        return made
    }

    private func source(_ image: any MediaImage, _ kit: Kit) throws -> Source {
        switch image {
        case let image as TextureImage: return Source(textures: [image.texture], yuv: nil, owners: [image])
        case let image as PixelImage:
            guard let yuv = image.yuv else {
                guard let all = texture(kit, image.buffer, 0, Self.format) else { throw Unavailable() }
                return Source(textures: [all.texture], yuv: nil, owners: [image, all.owner])
            }
            guard let luma = texture(kit, image.buffer, 0, .r8Unorm), let chroma = texture(kit, image.buffer, 1, .rg8Unorm) else {
                throw Unavailable()
            }
            return Source(textures: [luma.texture, chroma.texture], yuv: yuv, owners: [image, luma.owner, chroma.owner])
        default: throw Unavailable()
        }
    }

    /// 映像の1面を、複製せずに GPU から見える形にする。
    private func texture(_ kit: Kit, _ buffer: CVPixelBuffer, _ plane: Int, _ format: MTLPixelFormat) -> (texture: any MTLTexture, owner: CVMetalTexture)? {
        let planar = CVPixelBufferGetPlaneCount(buffer) > 0
        let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
        var made: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, kit.cache, buffer, nil, format, width, height, plane, &made
        ) == kCVReturnSuccess, let made, let texture = CVMetalTextureGetTexture(made) else { return nil }
        return (texture, made)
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
