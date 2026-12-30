import Foundation
import LiveCore
import Synchronization
import Testing
@testable import LiveMediaCore

/// 初めに見た絵の真ん中に、正面の顔が1つあると答えるモデル。
private final class FakeNets: FaceNets {
    struct Unsupported: Error {}

    final class Shop: Sendable {
        /// (開いた数, いま持っている数)
        let count = Mutex((opened: 0, alive: 0))
        let works: Bool

        init(works: Bool = true) { self.works = works }

        func open() throws -> FakeNets {
            count.withLock { $0.opened += 1 }
            guard works else { throw Unsupported() }
            count.withLock { $0.alive += 1 }
            return FakeNets(self)
        }
    }

    private let shop: Shop
    private var found = false
    private let points = FaceNumbersTests.faces["front"]!.points

    private init(_ shop: Shop) { self.shop = shop }

    deinit { shop.count.withLock { $0.alive -= 1 } }

    func detect(_ rgb: [Float], boxes: inout [Float], scores: inout [Float]) {
        scores = scores.map { _ in -50 }
        if found { return }
        found = true
        // 16x16 の升の、真ん中のすぐ右下。
        let at = (8 * 16 + 8) * 2
        scores[at] = 5
        let box: [Float] = [-4, -4, 40, 40, -14, -8, 6, -8]
        boxes.replaceSubrange(at * FaceNetShape.boxValues..<at * FaceNetShape.boxValues + box.count, with: box)
    }

    func landmarks(_ rgb: [Float], points: inout [Float]) -> Float {
        points = self.points
        return 1
    }
}

@Suite struct FaceDeskTests {
    private let world = World()
    private let shop: FakeNets.Shop
    private let renderer: FakeRenderer
    private let composer: SceneComposer
    private let design = DesignCanvas(.portrait)

    init() { self.init(shop: FakeNets.Shop()) }

    private init(shop: FakeNets.Shop) {
        self.shop = shop
        renderer = FakeRenderer(world)
        let painter = FakePainter()
        let parts = FaceParts(directory: FaceNumbersTests.assets, queue: world) { _ in try shop.open() }
        composer = SceneComposer(
            design, ArtworkStore(painter: painter, renderer: renderer, queue: world, worker: world),
            AnimationStore(painter: painter, renderer: renderer, queue: world, worker: world), FaceDesk(parts, renderer: renderer, queue: world)
        )
    }

    private static let main = Layer.camera(.init(id: "camera", facing: .front))
    private static let pip = Layer.cameraPip(.init(id: "pip", frame: Frame(x: 0.6, y: 0.6, width: 0.3, height: 0.3), cornerRadius: 1))

    private func source(_ width: Int = 720, _ height: Int = 1280) -> SceneComposer.Source {
        .init(image: FakeImage(width, height, "camera"), shape: SourceShape(width: width, height: height))
    }

    /// 30fps で描き続け、最後の1枚を返す。
    @discardableResult
    private func run(_ ms: Int64, _ effects: EffectSettings, _ quality: QualityState = quality(), _ layers: [Layer] = [main], pip: CameraFacing? = nil) -> RenderJob {
        var job: RenderJob?
        let end = world.nowNs + ms * 1_000_000
        while world.nowNs < end {
            job = composer.compose(.init(
                scene: Scene(id: "s", name: "s", layers: layers), effects: effects, quality: quality,
                mainCamera: (pip == nil ? .front : .back, source()), pipCamera: pip.map { ($0, source(480, 640)) },
                atNs: world.nowNs, nowMs: world.nowNs / 1_000_000, epochMs: 0
            ), width: 1_080, height: 1_920)
            world.advance(33)
        }
        return job!
    }

    private var sheets: Int { renderer.state.withLock { $0.sheets.count } }

    @Test func 顔に関わる項目が無ければ_読み取りもモデルも持たない() {
        let job = run(1_000, EffectSettings { $0.brightness = 0.5; $0.filter = FilterChoice("film") })
        #expect(!job.usesFaces && job.items[0].face == nil && job.color?.filter?.id == "film")
        #expect(sheets == 0 && shop.count.withLock { $0.opened } == 0)
    }

    @Test func 使うと顔に付き_切ると持っていたものを返す() throws {
        let on = run(1_000, EffectSettings { $0.shape.slim = 1; $0.makeup = Makeup("rose") })
        let face = try #require(on.items[0].face)
        #expect(on.usesFaces && face.faces.count == 1 && face.window == nil && face.hasMakeup && !face.hasSkin && face.needsTiles)
        // 真ん中の顔は、画面でも真ん中に出る。
        let nose = face.faces[0].position.map(0, 0)
        #expect(abs(nose.x) < 0.1 && abs(nose.y) < 0.1)
        #expect(shop.count.withLock { $0.opened == 1 && $0.alive == 1 })

        let before = sheets
        let off = run(500, EffectSettings())
        #expect(!off.usesFaces && off.items[0].face == nil && sheets == before)
        #expect(shop.count.withLock { $0.opened == 1 && $0.alive == 0 })
    }

    @Test func 形だけなら下ごしらえの絵を作らない() throws {
        let face = try #require(run(1_000, EffectSettings { $0.shape.eyeSize = 1 }).items[0].face)
        #expect(!face.needsTiles && face.faces[0].hasPatch && face.faces[0].mesh.isEmpty)
        #expect(face.faces[0].offsets.contains { $0 != .zero })
    }

    @Test func 顔を探すのは毎秒15回ほどで_温まったら減らす() {
        let effects = EffectSettings { $0.smoothing = 1 }
        run(1_000, effects)
        var before = sheets
        run(2_000, effects)
        #expect((26...31).contains(sheets - before), "\(sheets - before)")
        run(1_000, effects, quality(level: .warm))
        before = sheets
        run(2_000, effects, quality(level: .warm))
        #expect((17...21).contains(sheets - before), "\(sheets - before)")
    }

    @Test func 前後を同時に映すと_前のカメラの小窓だけに掛け_枠の中に収める() throws {
        let job = run(1_000, EffectSettings { $0.smoothing = 1 }, quality(), [Self.main, Self.pip], pip: .front)
        #expect(job.items[0].face == nil)
        let window = try #require(job.items[1].face?.window)
        #expect(window == .init(width: 324, height: 576))
        let place = job.items[1].face!.faces[0].position.map(0, 0)
        #expect(abs(place.x) < 0.1 && abs(place.y) < 0.1)
        // 小窓が後ろのカメラなら、主の映像に掛ける。
        #expect(run(1_000, EffectSettings { $0.smoothing = 1 }, quality(), [Self.main, Self.pip], pip: .back).items[1].face == nil)
    }

    @Test func モデルを動かせない端末では_顔の補正だけをあきらめる() {
        let broken = FaceDeskTests(shop: FakeNets.Shop(works: false))
        let job = broken.run(2_000, EffectSettings { $0.smoothing = 1 })
        #expect(job.items.count == 1 && job.items[0].face == nil)
        #expect(broken.shop.count.withLock { $0.opened } <= 2 && broken.sheets <= 2)
    }

    @Test func 読み取りに失敗しても次のコマでやり直す() {
        renderer.state.withLock { $0.mode = .suspended }
        #expect(run(500, EffectSettings { $0.smoothing = 1 }).items[0].face == nil)
        renderer.state.withLock { $0.mode = .fine }
        #expect(run(500, EffectSettings { $0.smoothing = 1 }).items[0].face != nil)
    }

    @Test func 顔の上に置く四角は_角度のある絵でも同じ所を指す() throws {
        // 横に寝た絵を立て、左右を反転したとき。
        let shape = SourceShape(width: 1280, height: 720, rotationDeg: 90, mirrored: true)
        let space = ViewSpace(shape)
        #expect(space.width == 720 && space.height == 1280)
        let uv = Geometry.crop(shape, layerW: 720, layerH: 1280)
        for (x, y) in [(0, 0), (720, 0), (200, 900)] as [(Float, Float)] {
            let (a, b) = (space.toImage.map(x, y), uv.map(x / 720, y / 1280))
            #expect(abs(a.x - b.x) < 1e-5 && abs(a.y - b.y) < 1e-5)
        }
    }
}
