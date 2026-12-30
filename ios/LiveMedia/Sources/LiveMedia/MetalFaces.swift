#if os(iOS)
import Foundation
import LiveMediaCore
@preconcurrency import Metal

/// 顔の補正のための GPU の置き場。使っているあいだだけ持つ。手順は `FaceDrawing`。`MetalRenderer` の列だけで使う。
final class MetalFaces {
    /// 顔1つぶんの下ごしらえの絵。
    private struct Desk {
        let tile: any MTLTexture
        let across: any MTLTexture
        let soft: any MTLTexture
        let maps: [any MTLTexture]

        init(_ gear: MetalGear) throws {
            tile = try gear.target(FaceDrawing.tile, FaceDrawing.tile)
            across = try gear.target(FaceDrawing.soft, FaceDrawing.soft)
            soft = try gear.target(FaceDrawing.soft, FaceDrawing.soft)
            maps = try (0..<FaceMesh.regionMaps).map { _ in try gear.target(FaceDrawing.map, FaceDrawing.map) }
        }
    }

    /// 動かない三角形。
    fileprivate struct Shape {
        let fixed: any MTLBuffer
        let indices: any MTLBuffer
        let count: Int

        init(_ gear: MetalGear, _ fixed: [SIMD2<Float>], _ indices: [UInt16]) throws {
            (self.fixed, self.indices, count) = (try gear.buffer(fixed), try gear.buffer(indices), indices.count)
        }
    }

    private let gear: MetalGear
    private let directory: URL
    private let mesh: FaceMesh
    private let grid: Shape
    private let skin: Shape
    private let eyes: Shape
    private let eyesAndMouth: Shape
    /// 塗る場所。形だけのあいだは読み込まない。
    private var regions: [any MTLTexture] = []
    private var desks: [Desk] = []
    private var worn: (id: String, picture: any MTLTexture, shape: Shape)?
    private var small: (any MTLTexture)?
    private var sheet: (any MTLTexture)?

    init(_ gear: MetalGear, _ directory: URL) throws {
        (self.gear, self.directory) = (gear, directory)
        mesh = try FaceMesh(Data(contentsOf: directory.appending(path: "mesh.bin")))
        grid = try Shape(gear, ShapeGrid.places, ShapeGrid.triangles)
        skin = try Shape(gear, mesh.uv, mesh.skin)
        eyes = try Shape(gear, mesh.uv, mesh.eyes)
        eyesAndMouth = try Shape(gear, mesh.uv, mesh.eyes + mesh.mouth)
    }

    // MARK: - 描く

    /// 小窓を描き終えるまでの1枚。
    func window(_ size: FaceDrawing.Size) throws -> any MTLTexture {
        if let small, small.width == size.width, small.height == size.height { return small }
        let made = try gear.target(size.width, size.height, MetalGear.canvas)
        small = made
        return made
    }

    /// 飾りの絵を読み、写し・塗る場所・ぼかしを作る。本番の1枚を描き始める前に呼ぶ。
    func prepare(_ commands: any MTLCommandBuffer, _ drawing: FaceDrawing, _ source: GpuSource) throws {
        if let accessory = drawing.accessory { _ = try wearing(accessory) } else { worn = nil }
        guard drawing.needsTiles else {
            (regions, desks) = ([], [])
            return
        }
        if regions.isEmpty { regions = try loadRegions() }
        let clear = MTLClearColorMake(0, 0, 0, 0)
        for (i, face) in drawing.faces.enumerated() {
            if desks.count <= i { desks.append(try Desk(gear)) }
            let desk = desks[i]
            try gear.pass(commands, into: [desk.tile], clear: nil) { encoder in
                let draw = DrawUniforms(copying: face.tileUv, size: FaceDrawing.tile, yuv: source.yuv)
                try gear.quad(encoder, Shading(.copy, isYuv: source.yuv != nil), draw, source)
            }
            let moving = try gear.buffer(face.mesh)
            try gear.pass(commands, into: desk.maps, clear: clear) { encoder in
                encoder.set(face.uniforms)
                encoder.setFrontFacing(.counterClockwise)
                encoder.setRenderPipelineState(try gear.pipeline(Shading(.faceMap)))
                for (n, region) in regions.enumerated() { encoder.setFragmentTexture(region, index: n) }
                encoder.draw(skin, moving)
                encoder.setRenderPipelineState(try gear.pipeline(Shading(.faceInside)))
                encoder.draw(face.opensMouth ? eyesAndMouth : eyes, moving)
            }
            for (from, to, down) in [(desk.tile, desk.across, false), (desk.across, desk.soft, true)] {
                try gear.pass(commands, into: [to], clear: nil) { encoder in
                    encoder.set(face.uniforms)
                    try gear.quad(encoder, Shading(.faceBlur), DrawUniforms(blurringDown: down), GpuSource(textures: [from, desk.maps[0]], owners: []))
                }
            }
        }
    }

    /// カメラの絵を描いた上に、顔のまわりと飾りを重ねる。
    func draw(_ encoder: any MTLRenderCommandEncoder, _ drawing: FaceDrawing, _ source: GpuSource, _ color: ColorStage?) throws {
        var patch = Shading(.facePatch, isYuv: source.yuv != nil)
        (patch.hasSkin, patch.hasMakeup) = (drawing.hasSkin, drawing.hasMakeup)
        patch.use(color)
        var wear = Shading(.faceWear)
        wear.use(color)
        wear.blends = true
        for (i, face) in drawing.faces.enumerated() {
            encoder.set(DrawUniforms(position: face.position, uv: face.uv, color: color, yuv: source.yuv))
            encoder.set(face.uniforms)
            if patch.hasFilter { encoder.setFragmentTexture(try gear.cube(color?.filter), index: 2) }
            if face.hasPatch {
                encoder.setRenderPipelineState(try gear.pipeline(patch))
                encoder.set(source)
                if drawing.needsTiles {
                    for (n, texture) in ([desks[i].tile, desks[i].soft] + desks[i].maps).enumerated() { encoder.setFragmentTexture(texture, index: 3 + n) }
                }
                encoder.draw(grid, try gear.buffer(face.offsets))
            }
            if let accessory = drawing.accessory {
                let worn = try wearing(accessory)
                encoder.setRenderPipelineState(try gear.pipeline(wear))
                encoder.setFragmentTexture(worn.picture, index: 0)
                encoder.draw(worn.shape, try gear.buffer(face.wear))
            }
        }
    }

    // MARK: - 顔を探す用の絵

    /// `job` の升を1枚に描き、CPU から読める所へ写す仕事を `commands` に足す。
    func read(_ job: SheetJob, _ source: GpuSource, _ commands: any MTLCommandBuffer) throws -> any MTLBuffer {
        let width = FaceNetShape.meshSize
        if sheet == nil { sheet = try gear.target(width, SheetJob.maxRows) }
        let (sheet, length) = (sheet!, width * job.rows * 4)
        guard let out = gear.device.makeBuffer(length: length, options: .storageModeShared) else { throw GpuUnavailable() }
        try gear.pass(commands, into: [sheet], clear: MTLClearColorMake(0, 0, 0, 1)) { encoder in
            for cell in job.cells {
                encoder.setViewport(MTLViewport(
                    originX: 0, originY: Double(cell.row), width: Double(cell.size), height: Double(cell.size), znear: 0, zfar: 1
                ))
                let draw = DrawUniforms(copying: cell.uv, size: cell.size, yuv: source.yuv)
                try gear.quad(encoder, Shading(.copy, isYuv: source.yuv != nil), draw, source)
            }
        }
        guard let blit = commands.makeBlitCommandEncoder() else { throw GpuUnavailable() }
        blit.copy(
            from: sheet, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: job.rows, depth: 1), to: out, destinationOffset: 0,
            destinationBytesPerRow: width * 4, destinationBytesPerImage: length
        )
        blit.endEncoding()
        return out
    }

    // MARK: - 絵を読み込む

    private func loadRegions() throws -> [any MTLTexture] {
        let (side, count) = (FaceMesh.regionSize, FaceMesh.regionMaps)
        let bytes = try inflated("region.bin", size: side * side * 4 * count)
        return try gear.pictures((0..<count).map { bytes[$0 * side * side * 4..<($0 + 1) * side * side * 4] }, side, side)
    }

    private func wearing(_ accessory: Accessory) throws -> (id: String, picture: any MTLTexture, shape: Shape) {
        if let worn, worn.id == accessory.id { return worn }
        let (width, height) = (accessory.textureWidth, accessory.textureHeight)
        let bytes = try inflated("accessory_\(accessory.id).bin", size: width * height * 4)
        let made = (accessory.id, try gear.pictures([bytes], width, height)[0], try Shape(gear, accessory.uv, accessory.triangles))
        worn = made
        return made
    }

    /// zlib で縮めたファイル。OS の口は中身（Deflate）だけを読むので、頭の2バイトと後ろの確かめの4バイトを外す。
    private func inflated(_ name: String, size: Int) throws -> Data {
        let packed = try Data(contentsOf: directory.appending(path: name))
        guard packed.count > 6 else { throw GpuUnavailable() }
        let bytes = try NSData(data: packed.dropFirst(2).dropLast(4)).decompressed(using: .zlib) as Data
        guard bytes.count == size else { throw GpuUnavailable() }
        return bytes
    }
}

extension MetalGear {
    fileprivate func buffer<Element>(_ values: [Element]) throws -> any MTLBuffer {
        let made = values.withUnsafeBytes { bytes in
            bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }
        }
        guard let made else { throw GpuUnavailable() }
        return made
    }

    /// 縮めても細い線が途切れないよう、小さい写しも作る。
    fileprivate func pictures(_ contents: [Data], _ width: Int, _ height: Int) throws -> [any MTLTexture] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.scratch, width: width, height: height, mipmapped: true)
        guard let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else { throw GpuUnavailable() }
        defer {
            blit.endEncoding()
            commands.commit()
        }
        return try contents.map { content in
            guard let texture = device.makeTexture(descriptor: descriptor) else { throw GpuUnavailable() }
            content.withUnsafeBytes { bytes in
                texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes.baseAddress!, bytesPerRow: width * 4)
            }
            blit.generateMipmaps(for: texture)
            return texture
        }
    }
}

extension MTLRenderCommandEncoder {
    fileprivate func draw(_ shape: MetalFaces.Shape, _ moving: any MTLBuffer) {
        setVertexBuffer(moving, offset: 0, index: 2)
        setVertexBuffer(shape.fixed, offset: 0, index: 3)
        drawIndexedPrimitives(type: .triangle, indexCount: shape.count, indexType: .uint16, indexBuffer: shape.indices, indexBufferOffset: 0)
    }
}
#endif
