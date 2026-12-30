import Foundation
import LiveCore
import LiveCoreTesting
@testable import LiveMediaCore
import Testing

extension ShaderTests {
    /// 作り物の顔1つに、本番と同じ順番で補正を掛ける。顔の点は `testdata/face/` のもの（顔の幅は約160画素）。
    @Suite struct FaceShaderTests {
        private struct Sample: Decodable {
            struct Face: Decodable {
                var id: String
                var points: [Float]
            }

            var faces: [Face]
        }

        private static let renderer = try! CpuRenderer(CpuRenderer.directory)
        private static let points: [SIMD3<Float>] = {
            let sample = try! JSONDecoder().decode(Sample.self, from: Data(contentsOf: TestData.root.appending(path: "face/faces.json")))
            let p = sample.faces.first { $0.id == "front" }!.points
            return (0..<FaceMesh.points).map { SIMD3(p[$0 * 3], p[$0 * 3 + 1], p[$0 * 3 + 2]) }
        }()

        /// 絵の大きさと、顔の真ん中。
        private static let (width, height) = (288, 352)
        private static let shift = SIMD2<Float>(16, 40)

        private static func at(_ i: Int) -> (Int, Int) { (Int(points[i].x + shift.x), Int(points[i].y + shift.y)) }

        /// 顔の点を取り終えた顔。
        private static func view(_ skin: SIMD3<Float>, _ place: (SIMD2<Float>) -> SIMD2<Float> = { $0 }) -> FaceView {
            var tracker = FaceTracker(CpuRenderer.mesh)
            let moved = points.map { SIMD3(place($0.xy + shift), $0.z) }
            let colors = FaceColors(skin: skin, lip: skin * SIMD3(0.9, 0.6, 0.65))
            tracker.accept(FaceReport(atNs: 0, samples: [FaceSample(trackId: -1, points: moved, presence: 1, colors: colors)]))
            var view = tracker.frame(0)[0]
            view.strength = 1
            return view
        }

        /// 肌の色に、細かいむらを足した絵。目は白く、唇は赤い。
        private static func picture(_ skin: SIMD3<Float>) -> Picture {
            let (lip, top) = (at(13), at(0).1)
            let eyes = [at(468), at(473)]
            return Picture(width, height) { x, y in
                let noise: Float = (x * 7 + y * 13) % 5 < 2 ? 0.03 : -0.02
                if eyes.contains(where: { abs(x - $0.0) < 9 && abs(y - $0.1) < 4 }) { return [0.9, 0.9, 0.9, 1] }
                let isLip = abs(x - lip.0) < 22 && y >= top && y < at(17).1
                let c = (isLip ? skin * SIMD3(0.9, 0.6, 0.65) : skin) + (isLip ? 0 : noise)
                return [c.x, c.y, c.z, 1]
            }
        }

        private static func render(
            _ source: Picture, _ skin: SIMD3<Float>, _ effects: EffectSettings, shape: SourceShape? = nil, frame: Frame = .full, radius: Float = 0,
            view made: FaceView? = nil
        ) -> Picture {
            var budget = FaceBudget()
            let quality = QualityState(
                thermalLevel: .normal, resolution: .p1080, fps: 30, videoBitrateKbps: 6_000, widgetFps: 15, beauty: .full, preview: .full
            )
            let shape = shape ?? SourceShape(width: width, height: height)
            let (w, h) = (frame.width * Float(width), frame.height * Float(height))
            var item = DrawItem(
                image: source, position: Geometry.placement(frame, canvasW: width, canvasH: height), uv: Geometry.crop(shape, layerW: w, layerH: h),
                opacity: 1, isVideo: true, width: w, height: h, cornerRadius: radius
            )
            if let look = budget.next(effects, quality, nowMs: 0) {
                item.face = FaceDrawing(look, [made ?? view(skin)], on: item, shape: shape, mesh: CpuRenderer.mesh, canvasW: width, canvasH: height)
            }
            return renderer.draw(RenderJob(items: [item], color: ColorStage(effects), usesFaces: true, width: width, height: height))
        }

        private static func roughness(_ p: Picture, _ center: (Int, Int)) -> Float {
            let values = (-8...8).flatMap { y in (-8...8).map { p[center.0 + $0, center.1 + y][1] } }
            let mean = values.reduce(0, +) / Float(values.count)
            return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(values.count)).squareRoot()
        }

        private static func differs(_ a: Picture, _ b: Picture, _ x: Int, _ y: Int) -> Float { zip(a[x, y], b[x, y]).map { abs($0 - $1) }.max()! }

        private static let skins: [SIMD3<Float>] = [SIMD3(0.88, 0.70, 0.60), SIMD3(0.45, 0.31, 0.24)]

        @Test func 肌のむらは明るい肌でも濃い肌でも減り_顔から離れた所は変わらない() {
            for skin in Self.skins {
                let source = Self.picture(skin)
                let out = Self.render(source, skin, EffectSettings { $0.smoothing = 1 })
                let cheek = Self.at(50)
                #expect(Self.roughness(out, cheek) < Self.roughness(source, cheek) * 0.75, "\(skin)")
                #expect(Self.differs(out, source, 3, 3) < 5e-3 && Self.differs(out, source, 280, 345) < 5e-3)
            }
        }

        @Test func 肌の明るさは顔に掛かり_目の中には掛からない() {
            let skin = Self.skins[0]
            let source = Self.picture(skin)
            let out = Self.render(source, skin, EffectSettings { $0.skin.brightness = 1 })
            let (cheek, eye) = (Self.at(50), Self.at(468))
            #expect(out[cheek.0, cheek.1][1] > source[cheek.0, cheek.1][1] + 0.05)
            #expect(Self.differs(out, source, eye.0, eye.1) < 0.02)
        }

        @Test func 口紅は唇にだけ乗る() {
            let skin = Self.skins[0]
            let source = Self.picture(skin)
            let out = Self.render(source, skin, EffectSettings { $0.makeup = Makeup("crimson", amount: 1) })
            let (lip, chin) = (Self.at(14), Self.at(199))
            let before = source[lip.0, lip.1 + 4], after = out[lip.0, lip.1 + 4]
            #expect(after[1] < before[1] - 0.1 && after[0] > after[1] * 2, "\(before) → \(after)")
            #expect(Self.differs(out, source, chin.0, chin.1) < 0.02)
        }

        @Test func 小顔は輪郭を内へ寄せ_輪の外と格子の継ぎ目は元のまま() {
            let skin = Self.skins[0]
            // 顔の中心からの向きで色が決まる絵。横へずれた分だけ赤が変わる。
            let source = Picture(Self.width, Self.height) { x, y in [Float(x) / 288, Float(y) / 352, 0.5, 1] }
            let out = Self.render(source, skin, EffectSettings { $0.shape.slim = 1 })
            let (left, right) = (Self.at(58), Self.at(288))
            #expect(out[left.0 + 4, left.1][0] < source[left.0 + 4, left.1][0] - 0.01)
            #expect(out[right.0 - 4, right.1][0] > source[right.0 - 4, right.1][0] + 0.01)
            for x in stride(from: 0, to: Self.width, by: 7) {
                #expect(Self.differs(out, source, x, 1) < 5e-3)
                // 隣との差が跳ばない（格子の継ぎ目・折り重なりが無い）。
                if x > 0 { #expect(abs(out[x, left.1][0] - out[x - 1, left.1][0]) < 0.02) }
            }
        }

        @Test(arguments: [0, 90, 180, 270], [false, true]) func 絵の届く向きが違っても_同じ見た目になる(_ rotation: Int, _ mirrored: Bool) {
            let skin = Self.skins[0]
            let effects = EffectSettings { $0.shape.eyeSize = 1; $0.makeup = Makeup("rose", amount: 1) }
            let upright = Self.picture(skin)
            let whole = SourceShape(width: Self.width, height: Self.height)
            let expected = Self.render(upright, skin, effects, shape: whole)
            // 立てて反転すると `upright` になる、寝た絵。
            let isTurned = rotation % 180 == 90
            let shape = SourceShape(
                width: isTurned ? Self.height : Self.width, height: isTurned ? Self.width : Self.height, rotationDeg: rotation, mirrored: mirrored
            )
            let back = Geometry.crop(shape, layerW: Float(Self.width), layerH: Float(Self.height)).inverse
            let source = Picture(shape.width, shape.height) { x, y in
                let p = back.map((Float(x) + 0.5) / Float(shape.width), (Float(y) + 0.5) / Float(shape.height))
                return upright[Int(p.x * Float(Self.width)), Int(p.y * Float(Self.height))]
            }
            let out = Self.render(source, skin, effects, shape: shape)
            for i in [13, 50, 159, 199, 280, 386] {
                let (x, y) = Self.at(i)
                #expect(Self.differs(out, expected, x, y) < 0.02, "\(i)")
            }
        }

        @Test func 小窓では_枠の外と角へ顔がはみ出さない() {
            let skin = Self.skins[0]
            let source = Self.picture(skin)
            let frame = Frame(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
            let out = Self.render(source, skin, EffectSettings { $0.shape.slim = 1; $0.accessory = "cat"; $0.makeup = Makeup("stage", amount: 1) }, frame: frame, radius: 60)
            #expect(out[140, 200] == [0, 0, 0, 1] && out[200, 170] == [0, 0, 0, 1])
            #expect(out[147, 179] == [0, 0, 0, 1] && out[285, 349] == [0, 0, 0, 1])
            let (x, y) = Self.at(14)
            let lip = out[144 + x / 2, 176 + y / 2 + 2]
            #expect(lip[0] > lip[1] * 2, "\(lip)")
        }

        @Test func 飾りは頭の上に付き_補正した顔の色は変えない() {
            let skin = Self.skins[0]
            let source = Self.picture(skin)
            let out = Self.render(source, skin, EffectSettings { $0.accessory = "glasses" })
            let (eye, chin) = (Self.at(468), Self.at(199))
            let around = (-30...30).map { Self.differs(out, source, eye.0 + $0, eye.1) }.max()!
            #expect(around > 0.1)
            #expect(Self.differs(out, source, chin.0, chin.1) < 5e-3)
        }
    }
}
