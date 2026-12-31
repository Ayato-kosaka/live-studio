import Foundation
import LiveCore
import LiveCoreTesting
import Testing
@testable import LiveMediaCore

/// 顔の補正の計算の結果を `testdata/face/` と突き合わせる。同じファイルを Android の試験も読む。
@Suite("顔の補正の数（両 OS 共通）")
struct FaceNumbersTests {
    static let assets = TestData.root.appending(path: "../android/media/src/main/resources/app/livecaster/media/face").standardizedFileURL
    static let mesh = try! FaceMesh(Data(contentsOf: assets.appending(path: "mesh.bin")))
    static let faces: [String: Faces.Face] = try! Dictionary(uniqueKeysWithValues: read(Faces.self, "faces.json").faces.map { ($0.id, $0) })
    static let colors = FaceColors(skin: SIMD3(0.8, 0.6, 0.5), lip: SIMD3(0.7, 0.4, 0.4))

    struct Faces: Codable {
        struct Face: Codable {
            var id: String
            var points, angles: [Float]
            var scale: Float
            var shift, roi: [Float]

            var places: [SIMD3<Float>] { (0..<FaceMesh.points).map { SIMD3(points[$0 * 3], points[$0 * 3 + 1], points[$0 * 3 + 2]) } }
        }

        var name: String
        var faces: [Face]
    }

    static func read<Value: Codable>(_ type: Value.Type, _ file: String) throws -> Value {
        try TestData.decodeStrictly(type, from: Data(contentsOf: TestData.root.appending(path: "face/\(file)")))
    }

    private func same(_ actual: [Float], _ expected: [Float], _ tolerance: Float, _ note: @autoclosure () -> String, _ at: SourceLocation = #_sourceLocation) {
        let near = actual.count == expected.count && zip(actual, expected).allSatisfy { abs($0 - $1) <= tolerance * max(1, abs($1)) }
        #expect(near, "\(note()): いま \(actual)、見本 \(expected)", sourceLocation: at)
    }

    private func list(_ v: SIMD2<Float>) -> [Float] { [v.x, v.y] }
    private func list(_ v: SIMD3<Float>) -> [Float] { [v.x, v.y, v.z] }
    private func list(_ r: Roi) -> [Float] { [r.center.x, r.center.y, r.size, r.angle] }
    private func roi(_ v: [Float]) -> Roi { Roi(center: SIMD2(v[0], v[1]), size: v[2], angle: v[3]) }

    // MARK: -

    struct Looks: Codable {
        struct Preset: Codable {
            var id, label: String
            var settings: EffectSettings
        }

        struct Makeup: Codable {
            var id, label: String
            var colors: [String]
            var amounts: [Float]
        }

        struct Filter: Codable {
            var id, label, tint: String
            var results: [[Float]]
        }

        struct Accessory: Codable {
            var id, label: String
            var places: [[[Float]]]
        }

        struct Adjust: Codable {
            var settings: EffectSettings
            var results: [[Float]]
        }

        var name: String
        var colors: [[Float]]
        var presets: [Preset]
        var makeup: [Makeup]
        var filters: [Filter]
        var accessories: [Accessory]
        var adjusts: [Adjust]
    }

    @Test func 用意してある見た目が同じ() throws {
        let sample = try Self.read(Looks.self, "looks.json")
        func hex(_ v: Int) -> String { String(format: "#%06X", v) }
        #expect(EffectPresets.all.map(\.id) == sample.presets.map(\.id) && EffectPresets.all.map(\.label) == sample.presets.map(\.label))
        for (preset, expected) in zip(EffectPresets.all, sample.presets) { #expect(preset.settings == expected.settings) }

        #expect(MakeupLooks.all.map(\.id) == sample.makeup.map(\.id) && MakeupLooks.all.map(\.label) == sample.makeup.map(\.label))
        for (m, expected) in zip(MakeupLooks.all, sample.makeup) {
            #expect([m.lip, m.cheek, m.brow, m.shadow, m.deep, m.liner].map(hex) == expected.colors)
            same(
                [m.lipAmount, m.lipBlur, m.lipShine, m.cheekAmount, m.browAmount, m.shadowAmount, m.deepAmount, m.shimmer, m.linerAmount, m.tearBag],
                expected.amounts, 1e-5, m.id
            )
        }
        #expect(ColorFilters.all.map(\.id) == sample.filters.map(\.id))
        for (choice, expected) in zip(EffectCatalog.filters, sample.filters) {
            #expect(choice.label == expected.label && choice.tint.map(hex) == expected.tint)
            let filter = try #require(ColorFilters.find(choice.id))
            for (c, result) in zip(sample.colors, expected.results) { same(list(filter.apply(SIMD3(c[0], c[1], c[2]))), result, 1e-4, filter.id) }
        }
        #expect(EffectCatalog.accessories.map(\.id) == sample.accessories.map(\.id))
        for (accessory, expected) in zip(Accessories.all, sample.accessories) {
            #expect(accessory.label == expected.label && accessory.parts.count == expected.places.count)
            for (part, places) in zip(accessory.parts, expected.places) {
                for ((u, v), place) in zip([(0, 0), (0.3, 0.7), (1, 1)] as [(Float, Float)], places) {
                    same(list(part.at(u, v)) + [part.shown(u)], place, 1e-4, accessory.id)
                }
            }
        }
        for adjust in sample.adjusts {
            let made = try #require(ColorAdjust(adjust.settings))
            for (c, result) in zip(sample.colors, adjust.results) { same(made.apply(c), result, 1e-4, "色の調整") }
        }
    }

    @Test func 頭の向きと切り抜く場所が同じ() {
        for face in Self.faces.values {
            let pose = HeadPose(fitting: face.places, to: Self.mesh)
            same([pose.yawDeg, pose.pitchDeg, pose.rollDeg], face.angles, 2e-3, face.id)
            same([pose.scale], [face.scale], 1e-4, face.id)
            same(list(pose.shift), face.shift, 1e-4, face.id)
            same(list(Roi(around: face.places)), face.roi, 1e-4, face.id)
        }
    }

    struct Shapes: Codable {
        struct Case: Codable {
            var face: String
            var shape: FaceShape
            var others, offsets, forward: [[Float]]
        }

        var name: String
        var cases: [Case]
    }

    /// その点の顔を、見つけてすぐ描く形にする。
    static func view(_ face: String) throws -> FaceView {
        var tracker = FaceTracker(mesh)
        tracker.accept(FaceReport(atNs: 0, samples: [FaceSample(trackId: -1, points: try #require(faces[face]).places, presence: 1, colors: colors)]))
        return try #require(tracker.frame(0).first)
    }

    @Test func 形の場が同じ() throws {
        for sample in try Self.read(Shapes.self, "shapes.json").cases {
            let view = try Self.view(sample.face)
            var offsets = [SIMD2<Float>](repeating: .zero, count: ShapeGrid.places.count)
            let others = sample.others.map { ShapeField.Other(center: SIMD2($0[0], $0[1]), scale: $0[2], strength: $0[3]) }
            let field = try #require(ShapeField(sample.shape, view.points, view.pose, others: others, offsets: &offsets))
            let some = stride(from: 0, to: offsets.count, by: 41).map { offsets[$0] }
            #expect(some.count == sample.offsets.count)
            same(some.flatMap(list), sample.offsets.flatMap(\.self), 5e-4, "\(sample.face) \(sample.shape)")
            let landmarks = [4, 10, 33, 61, 152, 159, 234, 291, 454]
            same(landmarks.flatMap { list(field.forward(view.points[$0].xy)) }, sample.forward.flatMap(\.self), 5e-4, sample.face)
        }
    }

    struct Tracking: Codable {
        struct Report: Codable {
            var atMs: Int64
            var face: String
            var move: [Float]
            var presence: Float
            var lip: [Float]
        }

        struct Face: Codable {
            var id: Int
            var center: [Float]
            var size, roll, strength, lipVisible: Float
            var nose: [Float]
            var yaw: Float
        }

        struct Step: Codable {
            var atMs: Int64
            var report: Report?
            var faces: [Face]
            var hurried: Bool
        }

        var name: String
        var steps: [Step]
    }

    @Test func 顔を追う動きが同じ() throws {
        var tracker = FaceTracker(Self.mesh)
        for step in try Self.read(Tracking.self, "tracking.json").steps {
            if let r = step.report {
                let points = try #require(Self.faces[r.face]).places.map { p in
                    SIMD3(SIMD2(r.move[0], r.move[1]) + (p.xy - 128).turned(r.move[3]) * r.move[2], p.z * r.move[2])
                }
                let colors = FaceColors(skin: Self.colors.skin, lip: SIMD3(r.lip[0], r.lip[1], r.lip[2]), mouthLine: 0.2, eyesSeen: SIMD2(1, 0.6))
                let id = tracker.requests(1).first?.id ?? -1
                tracker.accept(FaceReport(atNs: r.atMs * 1_000_000, samples: [FaceSample(trackId: id, points: points, presence: r.presence, colors: colors)]))
            }
            let faces = tracker.frame(step.atMs * 1_000_000)
            #expect(faces.map(\.id) == step.faces.map(\.id) && tracker.isHurried == step.hurried, "\(step.atMs)")
            for (face, expected) in zip(faces, step.faces) {
                same(list(face.center) + [face.size], expected.center + [expected.size], 5e-4, "\(step.atMs)")
                same(
                    [face.roll, face.strength, face.lipVisible] + list(face.points[4]),
                    [expected.roll, expected.strength, expected.lipVisible] + expected.nose, 5e-4, "\(step.atMs)"
                )
                same([face.pose.yawDeg], [expected.yaw], 5e-3, "\(step.atMs)")
            }
        }
    }

    struct Boxes: Codable {
        struct Raw: Codable {
            var index: Int
            var score: Float
            var values: [Float]
        }

        var name: String
        var from: [Float]
        var raw: [Raw]
        var expect: [[Float]]
    }

    @Test func モデルの出力の読み方が同じ() throws {
        let sample = try Self.read(Boxes.self, "boxes.json")
        var boxes = [Float](repeating: 0, count: FaceNetShape.boxes * FaceNetShape.boxValues)
        var scores = [Float](repeating: -50, count: FaceNetShape.boxes)
        for raw in sample.raw {
            scores[raw.index] = raw.score
            boxes.replaceSubrange(raw.index * FaceNetShape.boxValues..<(raw.index + 1) * FaceNetShape.boxValues, with: raw.values)
        }
        let found = FaceBoxes.decode(boxes, scores, from: roi(sample.from), limit: 3)
        #expect(found.count == sample.expect.count)
        for (box, expected) in zip(found, sample.expect) { same(list(box.roi) + [box.score], expected, 1e-4, "顔の枠") }
    }

    struct Colors: Codable {
        struct Case: Codable {
            var face: String
            var nose, skin, lip: [Float]
            var mouthLine: Float
            var eyesSeen: [Float]
        }

        var name: String
        var roi: [Float]
        var cases: [Case]
    }

    /// 見本の点を答えるだけのモデル。
    private final class Said: FaceNets {
        let answer: [Float]
        init(_ answer: [Float]) { self.answer = answer }

        func detect(_ rgb: [Float], boxes: inout [Float], scores: inout [Float]) { scores = scores.map { _ in -50 } }

        func landmarks(_ rgb: [Float], points: inout [Float]) -> Float {
            points = answer
            return 1
        }
    }

    @Test func 肌と唇の色の測り方が同じ() throws {
        let sample = try Self.read(Colors.self, "colors.json")
        // 絵の式は testdata/README.md。
        var pixels: [UInt8] = []
        for y in 0..<256 {
            for x in 0..<256 {
                let shade = (x * 7 + y * 13) % 23 - y / 8 - ((x / 9 + y / 11) % 5 == 0 ? 60 : 0)
                pixels += [UInt8(205 + shade), UInt8(160 + shade), UInt8(140 + shade), 255]
            }
        }
        for expected in sample.cases {
            let reader = FaceReader(Said(try #require(Self.faces[expected.face]).points))
            let report = try reader.read(FaceSheet(atNs: 0, faces: [(id: -1, roi: roi(sample.roi))]), pixels)
            let found = try #require(report.samples.first)
            same(list(found.points[4]), expected.nose, 1e-4, expected.face)
            same(
                list(found.colors.skin) + list(found.colors.lip) + [found.colors.mouthLine] + list(found.colors.eyesSeen),
                expected.skin + expected.lip + [expected.mouthLine] + expected.eyesSeen, 1e-4, expected.face
            )
        }
    }

    struct Heat: Codable {
        struct Step: Codable {
            var atMs: Int64
            var thermal: ThermalLevel
            var beauty: BeautyCap
            var on: Bool
            var look: [Float]?
        }

        var name: String
        var settings: EffectSettings
        var steps: [Step]
    }

    /// 画面の知らせ（`FacePart`）が、映像で実際に消したものと食い違わない。
    @Test func 知らせに使う判定が映像と同じ() {
        for level in ThermalLevel.allCases {
            for beauty in [BeautyCap.off, .light, .full] {
                var q = quality()
                (q.thermalLevel, q.beauty) = (level, beauty)
                let kept = FaceBudget.keptGroups(q)
                #expect(FacePart.allCases.map(q.allows) == FacePart.allCases.indices.map { $0 >= FacePart.allCases.count - kept }, "\(level) \(beauty)")
            }
        }
    }

    @Test func 熱と設定からの強さが同じ() throws {
        let sample = try Self.read(Heat.self, "heat.json")
        var budget = FaceBudget()
        for step in sample.steps {
            var now = quality()
            (now.thermalLevel, now.beauty) = (step.thermal, step.beauty)
            let settings = step.on ? sample.settings : EffectSettings { $0.filter = FilterChoice("film") }
            let look = budget.next(settings, now, nowMs: step.atMs)
            #expect((look == nil) == (step.look == nil), "\(step.atMs)")
            guard let look, let expected = step.look else { continue }
            same(
                [
                    look.shape.slim, look.smoothing, look.skin.gloss, look.makeup == nil ? 0 : look.makeupAmounts.lip,
                    look.accessory == nil ? 0 : look.accessoryOpacity, Float(look.lookupsPerSec),
                ], expected, 1e-4, "\(step.atMs)"
            )
        }
    }
}
