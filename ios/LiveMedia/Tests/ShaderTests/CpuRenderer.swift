import Foundation
import LiveCore
@testable import LiveMediaCore
import ShaderHarness

/// RGBA の Float で持つ絵。
final class Picture: MediaImage, @unchecked Sendable {
    let width: Int
    let height: Int
    var pixels: [Float]

    init(_ width: Int, _ height: Int, _ color: (Int, Int) -> [Float] = { _, _ in [0, 0, 0, 1] }) {
        (self.width, self.height) = (width, height)
        pixels = []
        pixels.reserveCapacity(width * height * 4)
        for y in 0..<height { for x in 0..<width { pixels += color(x, y) } }
    }

    init(_ width: Int, _ height: Int, bytes: [UInt8]) {
        (self.width, self.height) = (width, height)
        pixels = bytes.map { Float($0) / 255 }
    }

    subscript(x: Int, y: Int) -> [Float] { Array(pixels[(y * width + x) * 4..<(y * width + x) * 4 + 4]) }
}

/// `MetalRenderer` と同じ順番で、同じシェーダーを CPU で動かす。
final class CpuRenderer: VideoRenderer, @unchecked Sendable {
    private let regions: [Picture]
    private let directory: URL

    init(_ directory: URL) throws {
        self.directory = directory
        let (side, count) = (FaceMesh.regionSize, FaceMesh.regionMaps)
        let bytes = try Self.inflate(directory.appending(path: "region.bin"), size: side * side * 4 * count)
        regions = (0..<count).map { Picture(side, side, bytes: Array(bytes[$0 * side * side * 4..<($0 + 1) * side * side * 4])) }
    }

    static func inflate(_ url: URL, size: Int) throws -> [UInt8] {
        let packed = [UInt8](try Data(contentsOf: url))
        var out = [UInt8](repeating: 0, count: size)
        guard harness_inflate(packed, Int32(packed.count), &out, Int32(size)) else { throw ContractError("読めない: \(url.lastPathComponent)") }
        return out
    }

    func makeImage(_ picture: PaintedPicture) -> (any MediaImage)? { nil }

    func render(_ job: RenderJob, done: @escaping @Sendable (RenderResult) -> Void) { done(.image(draw(job), ms: 0)) }

    func read(_ job: SheetJob, done: @escaping @Sendable ([UInt8]?) -> Void) {
        let out = Picture(FaceNetShape.meshSize, job.rows)
        for cell in job.cells {
            let part = copy(job.image as! Picture, cell.uv, cell.size)
            for y in 0..<cell.size {
                let (from, to) = (y * cell.size * 4, ((cell.row + y) * out.width) * 4)
                out.pixels.replaceSubrange(to..<to + cell.size * 4, with: part.pixels[from..<from + cell.size * 4])
            }
        }
        done(out.pixels.map { UInt8($0 * 255 + 0.5) })
    }

    func draw(_ job: RenderJob) -> Picture {
        let out = Picture(job.width, job.height)
        for item in job.items {
            let source = item.image as! Picture
            guard let face = item.face else {
                video(source, DrawUniforms(item, color: job.color, yuv: nil), job.color, rounded: item.cornerRadius > 0, onto: out)
                continue
            }
            let target = face.window.map { Picture($0.width, $0.height) } ?? out
            let whole = DrawUniforms(position: .fullscreen, uv: item.uv, color: job.color)
            video(source, face.window == nil ? DrawUniforms(item, color: job.color, yuv: nil) : whole, job.color, rounded: false, onto: target)
            for one in face.faces { draw(one, of: face, source, job.color, onto: target) }
            if face.window != nil {
                var last = item
                last.uv = .identity
                video(target, DrawUniforms(last, color: nil, yuv: nil), nil, rounded: item.cornerRadius > 0, onto: out)
            }
        }
        return out
    }

    private func video(_ source: Picture, _ uniforms: DrawUniforms, _ color: ColorStage?, rounded: Bool, onto target: Picture) {
        var flags = Self.flags(color)
        flags.isRounded = rounded
        Self.call(HarnessVideo, flags, draw: uniforms, [0: source], cube: color?.filter, onto: [target])
    }

    private func copy(_ source: Picture, _ uv: Affine, _ size: Int) -> Picture {
        let out = Picture(size, size)
        Self.call(HarnessCopy, HarnessFlags(), draw: DrawUniforms(copying: uv, size: size, yuv: nil), [0: source], onto: [out])
        return out
    }

    private func draw(_ one: FaceDrawing.Face, of face: FaceDrawing, _ source: Picture, _ color: ColorStage?, onto target: Picture) {
        var flags = Self.flags(color)
        (flags.hasSkin, flags.hasMakeup) = (face.hasSkin, face.hasMakeup)
        var textures = [0: source]
        if face.needsTiles {
            for (i, made) in prepare(one, source).enumerated() { textures[3 + i] = made }
        }
        let place = DrawUniforms(position: one.position, uv: one.uv, color: color)
        if one.hasPatch {
            Self.call(
                HarnessPatch, flags, draw: place, face: one.uniforms, textures, cube: color?.filter,
                mesh: (one.offsets, ShapeGrid.places, ShapeGrid.triangles), onto: [target]
            )
        }
        if let accessory = face.accessory {
            let (w, h) = (accessory.textureWidth, accessory.textureHeight)
            let bytes = try! Self.inflate(directory.appending(path: "accessory_\(accessory.id).bin"), size: w * h * 4)
            Self.call(
                HarnessWear, flags, draw: place, face: one.uniforms, [0: Picture(w, h, bytes: bytes)], cube: color?.filter,
                mesh: (one.wear, accessory.uv, accessory.triangles), onto: [target]
            )
        }
    }

    /// 写し・ぼかし・4枚の場所。
    func prepare(_ one: FaceDrawing.Face, _ source: Picture) -> [Picture] {
        let tile = copy(source, one.tileUv, FaceDrawing.tile)
        let maps = (0..<4).map { _ in Picture(FaceDrawing.map, FaceDrawing.map) { _, _ in [0, 0, 0, 0] } }
        let mesh = Self.mesh
        let textures = Dictionary(uniqueKeysWithValues: regions.enumerated().map { ($0, $1) })
        Self.call(HarnessMap, HarnessFlags(), face: one.uniforms, textures, mesh: (one.mesh, mesh.uv, mesh.skin), onto: maps)
        let inside = mesh.eyes + (one.opensMouth ? mesh.mouth : [])
        Self.call(HarnessInside, HarnessFlags(), face: one.uniforms, [:], mesh: (one.mesh, mesh.uv, inside), onto: maps)
        var soft = tile
        for down in [false, true] {
            let next = Picture(FaceDrawing.soft, FaceDrawing.soft)
            Self.call(HarnessBlur, HarnessFlags(), draw: DrawUniforms(blurringDown: down), face: one.uniforms, [0: soft, 1: maps[0]], onto: [next])
            soft = next
        }
        return [tile, soft] + maps
    }

    static let directory = URL(filePath: #filePath).deletingLastPathComponent().appending(
        path: "../../../../android/media/src/main/resources/app/livecaster/media/face"
    ).standardizedFileURL
    static let mesh = try! FaceMesh(Data(contentsOf: directory.appending(path: "mesh.bin")))

    static func flags(_ color: ColorStage?) -> HarnessFlags {
        var flags = HarnessFlags()
        flags.hasColor = color?.adjust != nil
        flags.hasFilter = color?.filter != nil
        return flags
    }

    static func call<Moving>(
        _ kind: HarnessKind, _ flags: HarnessFlags, draw: DrawUniforms? = nil, face: FaceUniforms? = nil, _ textures: [Int: Picture],
        cube: ColorFilter? = nil, mesh: (moving: [Moving], fixed: [SIMD2<Float>], indices: [UInt16])? = nil, onto targets: [Picture], blends: Bool = true
    ) {
        var kept: [UnsafeMutableRawPointer] = []
        defer { kept.forEach { $0.deallocate() } }
        func hold<T>(_ values: [T]) -> UnsafeRawPointer {
            let raw = UnsafeMutableRawPointer.allocate(byteCount: max(1, values.count * MemoryLayout<T>.stride), alignment: 16)
            raw.initializeMemory(as: T.self, from: values, count: values.count)
            kept.append(raw)
            return UnsafeRawPointer(raw)
        }
        var call = HarnessCall()
        (call.kind, call.flags, call.blends) = (kind, flags, blends)
        call.draw = draw.map { hold([$0]) }
        call.face = face.map { hold([$0]) }
        if let mesh {
            call.moving = hold(mesh.moving)
            call.fixed = hold(mesh.fixed)
            call.indices = hold(mesh.indices).assumingMemoryBound(to: UInt16.self)
            call.count = Int32(mesh.indices.count)
        }
        withUnsafeMutableBytes(of: &call.textures) { raw in
            let all = raw.bindMemory(to: HarnessTexture.self)
            for (i, p) in textures {
                all[i] = HarnessTexture(pixels: hold(p.pixels).assumingMemoryBound(to: Float.self), width: Int32(p.width), height: Int32(p.height))
            }
            if let cube {
                let side = Int32(ColorFilter.size)
                all[2] = HarnessTexture(
                    pixels: hold(cube.cube().map { Float($0) / 255 }).assumingMemoryBound(to: Float.self), width: side, height: side * side
                )
            }
        }
        let made = targets.map { target in
            HarnessTarget(
                pixels: UnsafeMutablePointer(mutating: hold(target.pixels).assumingMemoryBound(to: Float.self)), width: Int32(target.width),
                height: Int32(target.height)
            )
        }
        harness_draw(&call, made)
        // GPU の描き先と同じ、1色8ビットに丸める。
        for (target, out) in zip(targets, made) {
            target.pixels = UnsafeBufferPointer(start: out.pixels, count: target.pixels.count).map { ($0.clamped01 * 255).rounded() / 255 }
        }
    }

    static func call(
        _ kind: HarnessKind, _ flags: HarnessFlags, draw: DrawUniforms? = nil, face: FaceUniforms? = nil, _ textures: [Int: Picture],
        cube: ColorFilter? = nil, onto targets: [Picture], blends: Bool = true
    ) {
        call(kind, flags, draw: draw, face: face, textures, cube: cube, mesh: nil as ([SIMD2<Float>], [SIMD2<Float>], [UInt16])?, onto: targets, blends: blends)
    }
}

extension Float {
    fileprivate var clamped01: Float { min(max(self, 0), 1) }
}
