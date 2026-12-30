#if os(iOS)
@preconcurrency import CoreVideo
import LiveMediaCore
import LiveMediaParts
@preconcurrency import Metal

struct GpuUnavailable: Error {}

/// シェーダーの組み合わせ1つ。要らない計算は、組み立てるときに丸ごと外す。
struct Shading: Hashable {
    /// 名前は `.metal` の fragment の頭と同じ。
    enum Kind: String { case video, picture, copy, faceBlur, faceMap, faceInside, facePatch, faceWear }

    var kind: Kind
    var isYuv = false
    var hasSkin = false
    var hasMakeup = false
    var hasColor = false
    var hasFilter = false
    var isRounded = false
    /// 下の絵が透けるか。透けない絵は重ねる計算を外す。
    var blends = false

    init(_ kind: Kind, isYuv: Bool = false) { (self.kind, self.isYuv) = (kind, isYuv) }

    mutating func use(_ color: ColorStage?) {
        hasColor = color?.adjust != nil
        hasFilter = color?.filter != nil
    }

    fileprivate var vertex: String {
        switch kind {
        case .video, .picture, .copy: "quadVertex"
        case .faceBlur: "faceBlurVertex"
        case .faceMap, .faceInside: "faceMapVertex"
        case .facePatch: "facePatchVertex"
        case .faceWear: "faceWearVertex"
        }
    }

    /// 番号は `Look.h` の function_constant と同じ。
    fileprivate var constants: [Bool] { [isYuv, hasSkin, hasColor, isRounded, hasMakeup, hasFilter, hasSkin || hasMakeup] }

    fileprivate var targets: Int { kind == .faceMap || kind == .faceInside ? 4 : 1 }

    fileprivate var format: MTLPixelFormat {
        switch kind {
        case .video, .picture, .facePatch, .faceWear: MetalGear.canvas
        case .copy, .faceBlur, .faceMap, .faceInside: MetalGear.scratch
        }
    }
}

/// GPU が読む絵1枚ぶん。`owners` は、GPU が読み終わるまで放してはいけないもの。
struct GpuSource {
    var textures: [any MTLTexture]
    var yuv: YuvLayout?
    var owners: [AnyObject]
}

/// GPU の窓口と、組み立て済みのシェーダー。`MetalRenderer` の列だけで使う。
final class MetalGear {
    /// 合成した映像・そのほかの下ごしらえの画素の並び。
    static let canvas = MTLPixelFormat.bgra8Unorm
    static let scratch = MTLPixelFormat.rgba8Unorm

    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let cache: CVMetalTextureCache
    private let library: any MTLLibrary
    private var pipelines: [Shading: any MTLRenderPipelineState] = [:]
    private var cube: (id: String, texture: any MTLTexture)?

    init?() {
        var cache: CVMetalTextureCache?
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeDefaultLibrary(bundle: .module),
              CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess, let cache else { return nil }
        (self.device, self.queue, self.library, self.cache) = (device, queue, library, cache)
    }

    func pipeline(_ shading: Shading) throws -> any MTLRenderPipelineState {
        if let kept = pipelines[shading] { return kept }
        let constants = MTLFunctionConstantValues()
        for (index, flag) in shading.constants.enumerated() {
            var value = flag
            constants.setConstantValue(&value, type: .bool, index: index)
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: shading.vertex)
        descriptor.fragmentFunction = try library.makeFunction(name: shading.kind.rawValue + "Fragment", constantValues: constants)
        for i in 0..<shading.targets {
            let attachment = descriptor.colorAttachments[i]!
            attachment.pixelFormat = shading.format
            guard shading.blends else { continue }
            // どの絵も、透明度を掛け終えた色で書く。
            attachment.isBlendingEnabled = true
            attachment.sourceRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        let made = try device.makeRenderPipelineState(descriptor: descriptor)
        pipelines[shading] = made
        return made
    }

    /// `clear` が nil なら、前の中身を消さずに全部描き直す。
    func pass(
        _ commands: any MTLCommandBuffer, into targets: [any MTLTexture], clear: MTLClearColor?, _ draw: (any MTLRenderCommandEncoder) throws -> Void
    ) throws {
        let descriptor = MTLRenderPassDescriptor()
        for (i, target) in targets.enumerated() {
            let attachment = descriptor.colorAttachments[i]!
            attachment.texture = target
            attachment.loadAction = clear == nil ? .dontCare : .clear
            attachment.clearColor = clear ?? MTLClearColorMake(0, 0, 0, 0)
            attachment.storeAction = .store
        }
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor) else { throw GpuUnavailable() }
        defer { encoder.endEncoding() }
        try draw(encoder)
    }

    /// 四角を1つ描く。
    func quad(_ encoder: any MTLRenderCommandEncoder, _ shading: Shading, _ draw: DrawUniforms, _ source: GpuSource, _ color: ColorStage? = nil) throws {
        encoder.setRenderPipelineState(try pipeline(shading))
        encoder.set(draw)
        encoder.set(source)
        if shading.hasFilter { encoder.setFragmentTexture(try cube(color?.filter), index: 2) }
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    /// カメラ・外の映像・動画を1つ描く。
    func video(_ encoder: any MTLRenderCommandEncoder, _ draw: DrawUniforms, _ source: GpuSource, _ color: ColorStage?, isRounded: Bool, blends: Bool) throws {
        var shading = Shading(.video, isYuv: source.yuv != nil)
        shading.use(color)
        (shading.isRounded, shading.blends) = (isRounded, blends || isRounded)
        try quad(encoder, shading, draw, source, color)
    }

    /// フィルターの色の表。最後に使った1つだけを持つ。
    func cube(_ filter: ColorFilter?) throws -> any MTLTexture {
        guard let filter else { throw GpuUnavailable() }
        if let cube, cube.id == filter.id { return cube.texture }
        let side = ColorFilter.size
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = Self.scratch
        (descriptor.width, descriptor.height, descriptor.depth) = (side, side, side)
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw GpuUnavailable() }
        filter.cube().withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake3D(0, 0, 0, side, side, side), mipmapLevel: 0, slice: 0, withBytes: bytes.baseAddress!,
                bytesPerRow: side * 4, bytesPerImage: side * side * 4
            )
        }
        cube = (filter.id, texture)
        return texture
    }

    func dropCube() { cube = nil }

    /// 描き先にも読む元にもなる絵。
    func target(_ width: Int, _ height: Int, _ format: MTLPixelFormat = MetalGear.scratch) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .private
        guard let made = device.makeTexture(descriptor: descriptor) else { throw GpuUnavailable() }
        return made
    }

    func source(_ image: any MediaImage) throws -> GpuSource {
        switch image {
        case let image as TextureImage: return GpuSource(textures: [image.texture], yuv: nil, owners: [image])
        case let image as PixelImage:
            guard let yuv = image.yuv else {
                guard let all = texture(image.buffer, 0, Self.canvas) else { throw GpuUnavailable() }
                return GpuSource(textures: [all.texture], yuv: nil, owners: [image, all.owner])
            }
            guard let luma = texture(image.buffer, 0, .r8Unorm), let chroma = texture(image.buffer, 1, .rg8Unorm) else {
                throw GpuUnavailable()
            }
            return GpuSource(textures: [luma.texture, chroma.texture], yuv: yuv, owners: [image, luma.owner, chroma.owner])
        default: throw GpuUnavailable()
        }
    }

    /// 映像の1面を、複製せずに GPU から見える形にする。
    func texture(_ buffer: CVPixelBuffer, _ plane: Int, _ format: MTLPixelFormat) -> (texture: any MTLTexture, owner: CVMetalTexture)? {
        let planar = CVPixelBufferGetPlaneCount(buffer) > 0
        let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
        var made: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, buffer, nil, format, width, height, plane, &made
        ) == kCVReturnSuccess, let made, let texture = CVMetalTextureGetTexture(made) else { return nil }
        return (texture, made)
    }

    /// 出して、描き終わったら `done` を呼ぶ。それまで `owners` を預かる。
    func commit(_ commands: any MTLCommandBuffer, _ owners: [AnyObject], done: @escaping @Sendable (any MTLCommandBuffer) -> Void) {
        let held = Held(owners, cache)
        commands.addCompletedHandler { buffer in
            withExtendedLifetime(held) {}
            done(buffer)
        }
        commands.commit()
        CVMetalTextureCacheFlush(cache, 0)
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
}

extension MTLRenderCommandEncoder {
    func set(_ draw: DrawUniforms) { set(draw, at: 0) }
    func set(_ face: FaceUniforms) { set(face, at: 1) }

    private func set<Value>(_ value: Value, at index: Int) {
        withUnsafeBytes(of: value) { bytes in
            setVertexBytes(bytes.baseAddress!, length: bytes.count, index: index)
            setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: index)
        }
    }

    func set(_ source: GpuSource) {
        for (i, texture) in source.textures.enumerated() { setFragmentTexture(texture, index: i) }
    }
}
#endif
