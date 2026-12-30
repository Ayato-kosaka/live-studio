import Foundation
import LiveCore
import Testing
@testable import LiveMediaCore

@Suite struct GeometryTests {
    @Test func 枠の割合がそのまま画面の位置になる() {
        let m = Geometry.placement(Frame(x: 0.25, y: 0.1, width: 0.5, height: 0.2), canvasW: 1_080, canvasH: 1_920)
        #expect(near(m.map(0, 0), -0.5, 0.8))
        #expect(near(m.map(1, 1), 0.5, 0.4))
        #expect(Affine.fullscreen == Geometry.placement(.full, canvasW: 10, canvasH: 20))
    }

    @Test func 解像度を落としても見た目の位置は変わらない() {
        let frame = Frame(x: 0.3, y: 0.6, width: 0.4, height: 0.1, rotationDeg: 33)
        let large = Geometry.placement(frame, canvasW: 1_080, canvasH: 1_920)
        let small = Geometry.placement(frame, canvasW: 720, canvasH: 1_280)
        for (u, v) in [(0, 0), (1, 0), (0, 1), (1, 1)] as [(Float, Float)] {
            let there = small.map(u, v)
            #expect(near(large.map(u, v), there.x, there.y))
        }
    }

    @Test func 回転は時計回りで_縦長の画面でも形がゆがまない() {
        // 1000×2000 の画面の真ん中に、200×200 の正方形を90度回して置く。左上の角は右上へ動く。
        let m = Geometry.placement(Frame(x: 0.4, y: 0.45, width: 0.2, height: 0.1, rotationDeg: 90), canvasW: 1_000, canvasH: 2_000)
        #expect(near(m.map(0, 0), 0.2, 0.1))
        #expect(near(m.map(1, 0), 0.2, -0.1))
    }

    @Test func 絵は縦横比を保って枠の真ん中に収まり_中心と回転を変えない() {
        let half = Frame(x: 0, y: 0, width: 0.5, height: 0.5)
        #expect(ContentRect.fitInside(contentW: 200, contentH: 100, frame: half, canvasW: 200, canvasH: 200) == ContentRect(x: 0, y: 0.25, width: 1, height: 0.5))
        #expect(ContentRect.fitInside(contentW: 100, contentH: 200, frame: half, canvasW: 200, canvasH: 200) == ContentRect(x: 0.25, y: 0, width: 0.5, height: 1))
        let full = Frame(x: 0, y: 0, width: 1, height: 1, rotationDeg: 30)
        let fitted = ContentRect.fittedFrame(contentW: 1_920, contentH: 1_080, frame: full, canvasW: 1_080, canvasH: 1_920)
        #expect(fitted.width == 1 && near(fitted.height, 1_080 * 9 / 16 / 1_920) && fitted.rotationDeg == 30)
        #expect(near(fitted.y + fitted.height / 2, 0.5))
    }

    @Test func カメラの絵は_どの回し方でも正しく立ち_枠を満たす分だけ切り落とす() {
        // 届くのは横長。立てたときの左上が、届いた絵のどこか。
        let corner: [Int: (Float, Float)] = [0: (0, 0), 90: (0, 1), 180: (1, 1), 270: (1, 0)]
        for (rotation, expected) in corner {
            let shape = SourceShape(width: 1_920, height: 1_080, rotationDeg: rotation)
            let (w, h) = (Float(shape.upright.width), Float(shape.upright.height))
            #expect(near(Geometry.crop(shape, layerW: w, layerH: h).map(0, 0), expected.0, expected.1), "\(rotation)")
            var mirrored = shape
            mirrored.mirrored = true
            let right = Geometry.crop(shape, layerW: w, layerH: h).map(1, 0)
            #expect(near(Geometry.crop(mirrored, layerW: w, layerH: h).map(0, 0), right.x, right.y), "\(rotation)")
        }
        // 横長の絵を縦の枠に。左右を切り落とし、上下は全部使う。
        let crop = Geometry.crop(SourceShape(width: 1_920, height: 1_080), layerW: 1_080, layerH: 1_920)
        let (left, right) = (crop.map(0, 0), crop.map(1, 1))
        #expect(left.y == 0 && right.y == 1 && near(right.x - left.x, 9 * 9 / Float(16 * 16)) && near(left.x + right.x, 1))
    }

    @Test func 触った1点がカメラの絵のどこかを_描くときと同じ計算で戻す() {
        let shape = SourceShape(width: 1_080, height: 1_920)
        #expect(near(Geometry.sourcePoint(shape, frame: .full, canvasW: 1_080, canvasH: 1_920, x: 0.25, y: 0.1), 0.25, 0.1))
        let mirrored = SourceShape(width: 1_080, height: 1_920, mirrored: true)
        #expect(near(Geometry.sourcePoint(mirrored, frame: .full, canvasW: 1_080, canvasH: 1_920, x: 0.25, y: 0.1), 0.75, 0.1))
        // 縦の画の上半分に、切り抜いて出している。
        let top = Frame(x: 0, y: 0, width: 1, height: 0.5)
        #expect(near(Geometry.sourcePoint(shape, frame: top, canvasW: 1_080, canvasH: 1_920, x: 0.5, y: 0.25), 0.5, 0.5))
        #expect(near(Geometry.sourcePoint(shape, frame: top, canvasW: 1_080, canvasH: 1_920, x: 0, y: 0), 0, 0.25))
        // 枠の外は、いちばん近い端。
        #expect(near(Geometry.sourcePoint(shape, frame: top, canvasW: 1_080, canvasH: 1_920, x: 0.5, y: 0.9), 0.5, 0.75))
        // 回して小窓にしても、置く計算と戻す計算が打ち消し合う。
        let pip = Frame(x: 0.6, y: 0.7, width: 0.3, height: 0.2, rotationDeg: 40)
        let sensor = SourceShape(width: 1_920, height: 1_080, rotationDeg: 90, mirrored: true)
        let placed = Geometry.placement(pip, canvasW: 1_080, canvasH: 1_920).map(0.3, 0.8)
        let back = Geometry.sourcePoint(sensor, frame: pip, canvasW: 1_080, canvasH: 1_920, x: (placed.x + 1) / 2, y: (1 - placed.y) / 2)
        let direct = Geometry.crop(sensor, layerW: 0.3 * 1_080, layerH: 0.2 * 1_920).map(0.3, 0.8)
        #expect(near(back, direct.x, direct.y))
    }

    @Test func 向きは_端末を寝かせても回しても配信の途中で変わらない() {
        #expect(Geometry.cameraRotation(landscape: false, levelAngle: 90, previous: nil) == 90)
        #expect(Geometry.cameraRotation(landscape: true, levelAngle: 180, previous: 0) == 180)
        #expect(Geometry.cameraRotation(landscape: true, levelAngle: 90, previous: 180) == 180)
        #expect(Geometry.cameraRotation(landscape: true, levelAngle: 90, previous: nil) == 0)
        #expect(Geometry.cameraRotation(landscape: false, levelAngle: -90, previous: 90) == 270)
        #expect(Geometry.cameraRotation(landscape: false, levelAngle: 0, previous: nil) == 90)
    }

    @Test func 配信の大きさはどれも偶数() {
        for resolution in Resolution.allCases {
            let (w, h) = Geometry.canvas(resolution, .portrait)
            #expect(w % 2 == 0 && h % 2 == 0 && w < h)
            #expect(Geometry.canvas(resolution, .landscape) == (h, w))
        }
    }
}

@Suite struct EffectTests {
    @Test func 何もしない効果は計算を持たない() throws {
        #expect(ColorAdjust(EffectSettings()) == nil)
        #expect(ColorAdjust(try EffectSettings(smoothing: 1)) == nil)
        #expect(BeautyPlan(strength: BeautyPlan.targetStrength(0, cap: .full), cap: .full) == nil)
        #expect(BeautyPlan(strength: BeautyPlan.targetStrength(1, cap: .off), cap: .off) == nil)
    }

    @Test func 色の数は_Androidと同じ() throws {
        // Android の ColorAdjust に同じ値を入れたときの数（手で計算したもの）。
        let warm = try #require(ColorAdjust(EffectSettings(brightness: 0.1, warmth: 0.35)))
        #expect(near(warm.rows[0][0], 1.042) && near(warm.rows[2][2], 0.944) && warm.rows[0][1] == 0 && near(warm.lift, 0.08))
        let mono = try #require(ColorAdjust(EffectSettings(contrast: 0.15, saturation: -1)))
        for row in mono.rows {
            #expect(near(row[0], 1.06 * 0.2126) && near(row[1], 1.06 * 0.7152) && near(row[2], 1.06 * 0.0722) && near(row[3], -0.03))
        }
    }

    @Test func どのつまみの端でも白と黒の順番が逆にならない() throws {
        for b in [-1, 1] as [Float] {
            for c in [-1, 1] as [Float] {
                let adjust = try #require(ColorAdjust(EffectSettings(brightness: b, contrast: c)))
                let ramp = (0...20).map { adjust.apply(Array(repeating: Float($0) / 20, count: 3))[0] }
                #expect(zip(ramp, ramp.dropFirst()).allSatisfy { $1 >= $0 - 1e-6 }, "明るさ \(b)・コントラスト \(c)")
            }
        }
    }

    @Test func 熱の上限が下がると美肌は弱く軽くなり_一瞬では変わらない() throws {
        #expect(BeautyPlan.targetStrength(1, cap: .light) == 0.6)
        let full = try #require(BeautyPlan(strength: 1, cap: .full))
        let light = try #require(BeautyPlan(strength: 0.6, cap: .light))
        #expect(light.taps < full.taps && light.downscale > full.downscale)
        var fader = StrengthFader()
        let got = [(1, 0), (0, 250), (0, 5_000), (1, 5_500)].map { fader.next($0, nowMs: $1) }
        #expect(got == [1, 0.75, 0, 0.5])
    }
}
