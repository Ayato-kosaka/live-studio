import LiveCore
import LiveMediaCore
import ShaderHarness
import Testing

/// RGBA の Float で持つ絵。
private struct Picture {
    let width: Int
    let height: Int
    var pixels: [Float]

    init(_ width: Int, _ height: Int, _ color: (Int, Int) -> [Float]) {
        (self.width, self.height) = (width, height)
        pixels = (0..<height).flatMap { y in (0..<width).flatMap { x in color(x, y) } }
    }

    subscript(x: Int, y: Int) -> [Float] { Array(pixels[(y * width + x) * 4..<(y * width + x) * 4 + 4]) }
}

private final class NoImage: MediaImage {
    let width = 1
    let height = 1
}

private func item(
    uv: Affine = .identity, position: Affine = .fullscreen, opacity: Float = 1, beauty: BeautyPlan? = nil, size: (Float, Float) = (32, 32), radius: Float = 0
) -> DrawItem {
    DrawItem(
        image: NoImage(), position: position, uv: uv, opacity: opacity, isVideo: true, beauty: beauty, width: size.0, height: size.1, cornerRadius: radius
    )
}

private func draw(
    _ kind: HarnessKind, _ uniforms: DrawUniforms, _ flags: HarnessFlags, _ textures: [Picture], onto target: inout Picture, blends: Bool = true
) {
    let held = textures.map(\.pixels)
    func bind(_ i: Int, _ bound: [HarnessTexture]) {
        guard i < held.count else {
            withUnsafeBytes(of: uniforms) { raw in
                harness_draw(kind, flags, raw.baseAddress!, bound, Int32(bound.count), &target.pixels, Int32(target.width), Int32(target.height), blends)
            }
            return
        }
        held[i].withUnsafeBufferPointer { p in
            bind(i + 1, bound + [HarnessTexture(pixels: p.baseAddress!, width: Int32(textures[i].width), height: Int32(textures[i].height))])
        }
    }
    bind(0, [])
}

private func near(_ a: [Float], _ b: [Float], _ tolerance: Float = 2e-3) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= tolerance } }

// 切り替えの旗を1組しか持たないので、1つずつ動かす。
@Suite(.serialized)
struct ShaderTests {
    private func black(_ side: Int = 32) -> Picture { Picture(side, side) { _, _ in [0, 0, 0, 1] } }

    @Test func 渡す数の大きさがシェーダーの側と同じ() {
        #expect(MemoryLayout<DrawUniforms>.size == Int(harness_uniforms_size()))
        #expect(MemoryLayout<DrawUniforms>.stride == Int(harness_uniforms_size()))
    }

    @Test func 絵は左上から右下へそのまま写り_濃さが掛かる() {
        let source = Picture(32, 32) { x, y in [Float(x) / 32, Float(y) / 32, 0, 1] }
        var out = black()
        draw(.init(2), DrawUniforms(item(opacity: 0.5), color: nil, yuv: nil), HarnessFlags(), [source], onto: &out)
        #expect(near(out[4, 20], [4 / 64, 20 / 64, 0, 1]))
    }

    @Test(arguments: [0, 90, 180, 270]) func カメラの絵を立てて左右反転できる(_ rotation: Int) {
        // 立てたあとに、左上が赤・右上が緑・左下が青になる絵を、回す前の並びで作る。
        func upright(_ u: Float, _ v: Float) -> [Float] { v < 0.5 ? (u < 0.5 ? [1, 0, 0, 1] : [0, 1, 0, 1]) : (u < 0.5 ? [0, 0, 1, 1] : [1, 1, 1, 1]) }
        let source = Picture(32, 32) { x, y in
            let (s, t) = ((Float(x) + 0.5) / 32, (Float(y) + 0.5) / 32)
            return switch rotation {
            case 90: upright(1 - t, s)
            case 180: upright(1 - s, 1 - t)
            case 270: upright(t, 1 - s)
            default: upright(s, t)
            }
        }
        for mirrored in [false, true] {
            let shape = SourceShape(width: 32, height: 32, rotationDeg: rotation, mirrored: mirrored)
            var out = black()
            draw(.init(1), DrawUniforms(item(uv: Geometry.crop(shape, layerW: 32, layerH: 32)), color: nil, yuv: nil), HarnessFlags(), [source], onto: &out)
            #expect(near(out[mirrored ? 24 : 8, 8], [1, 0, 0, 1]) && near(out[mirrored ? 8 : 24, 8], [0, 1, 0, 1]))
            #expect(near(out[mirrored ? 24 : 8, 24], [0, 0, 1, 1]))
        }
    }

    /// 規格の式で符号化した値を戻して、元の色になるか。
    @Test(arguments: [false, true], [false, true]) func カメラの色が規格どおりに戻る(_ fullRange: Bool, _ is601: Bool) {
        let (kr, kb): (Float, Float) = is601 ? (0.299, 0.114) : (0.2126, 0.0722)
        for rgb: [Float] in [[0, 0, 0], [1, 1, 1], [1, 0, 0], [0, 1, 0], [0, 0, 1], [0.8, 0.6, 0.5]] {
            let y = kr * rgb[0] + (1 - kr - kb) * rgb[1] + kb * rgb[2]
            let (cb, cr) = ((rgb[2] - y) / (2 * (1 - kb)), (rgb[0] - y) / (2 * (1 - kr)))
            let luma = Picture(4, 4) { _, _ in [fullRange ? y : (16 + 219 * y) / 255, 0, 0, 1] }
            let chroma = Picture(2, 2) { _, _ in
                fullRange ? [cb + 0.5, cr + 0.5, 0, 1] : [(127.5 + 224 * cb) / 255, (127.5 + 224 * cr) / 255, 0, 1]
            }
            var out = black(4)
            draw(
                .init(1), DrawUniforms(item(), color: nil, yuv: YuvLayout(fullRange: fullRange, isBt601: is601)),
                HarnessFlags(isYuv: true, hasBeauty: false, hasColor: false, isRounded: false, hasInnerRing: false), [luma, chroma], onto: &out
            )
            #expect(near(out[1, 1], rgb, 5e-3), "\(rgb) → \(out[1, 1])")
        }
    }

    @Test func 色の調整はSwiftの式と同じ値になる() throws {
        let color = try #require(ColorAdjust(EffectSettings(brightness: 0.4, contrast: -0.3, saturation: 0.7, warmth: 0.5)))
        let source = Picture(8, 8) { x, y in [Float(x) / 7, Float(y) / 7, 0.4, 1] }
        var out = black(8)
        draw(
            .init(1), DrawUniforms(item(), color: color, yuv: nil),
            HarnessFlags(isYuv: false, hasBeauty: false, hasColor: true, isRounded: false, hasInnerRing: false), [source], onto: &out
        )
        for (x, y) in [(0, 0), (3, 5), (7, 7), (6, 1)] { #expect(near(out[x, y], color.apply(source[x, y]))) }
    }

    @Test func 角は丸く抜け_真ん中は残る() {
        let source = Picture(8, 8) { _, _ in [1, 1, 1, 1] }
        var out = black(64)
        draw(
            .init(1), DrawUniforms(item(size: (64, 64), radius: 32), color: nil, yuv: nil),
            HarnessFlags(isYuv: false, hasBeauty: false, hasColor: false, isRounded: true, hasInnerRing: false), [source], onto: &out
        )
        #expect(near(out[0, 0], [0, 0, 0, 1]) && near(out[8, 8], [0, 0, 0, 1]))
        #expect(near(out[32, 32], [1, 1, 1, 1]) && near(out[1, 32], [1, 1, 1, 1], 0.05))
    }

    /// 美肌の2段を続けて通す。
    private func beautify(_ source: Picture, _ beauty: BeautyPlan) throws -> Picture {
        let one = item(beauty: beauty, size: (Float(source.width), Float(source.height)))
        let (w, h) = try #require(one.smoothingSize(canvasW: source.width, canvasH: source.height))
        let flags = HarnessFlags(isYuv: false, hasBeauty: true, hasColor: false, isRounded: false, hasInnerRing: beauty.taps > 8)
        var smooth = Picture(w, h) { _, _ in [0, 0, 0, 0] }
        // 540 の画面と同じ広さで見る。
        var uniforms = DrawUniforms(smoothing: one, width: w, height: h, yuv: nil)
        uniforms.step *= 540 / Float(min(w, h))
        draw(.init(0), uniforms, flags, [source], onto: &smooth, blends: false)
        var out = source
        draw(.init(1), DrawUniforms(one, color: nil, yuv: nil), flags, [source, source, smooth], onto: &out)
        return out
    }

    private func roughness(_ p: Picture) -> Float {
        let values = (8..<p.height - 8).flatMap { y in (8..<p.width - 8).map { x in p[x, y][1] } }
        let mean = values.reduce(0, +) / Float(values.count)
        return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(values.count)).squareRoot()
    }

    /// 肌の色に、細かいむらを足す。
    private func patchy(_ base: [Float]) -> Picture {
        Picture(64, 64) { x, y in
            let noise: Float = (x * 7 + y * 13) % 5 < 2 ? 0.03 : -0.02
            return base.map { $0 + noise } + [1]
        }
    }

    @Test(arguments: [BeautyCap.light, .full]) func 肌のむらは減り_肌でない色と輪郭は変わらない(_ cap: BeautyCap) throws {
        let beauty = try #require(BeautyPlan(strength: 1, cap: cap))
        for skin: [Float] in [[0.88, 0.70, 0.60], [0.45, 0.31, 0.24]] {
            let before = patchy(skin)
            #expect(roughness(try beautify(before, beauty)) < roughness(before) * 0.6, "\(skin)")
        }
        let sky = patchy([0.3, 0.5, 0.9])
        #expect(roughness(try beautify(sky, beauty)) > roughness(sky) * 0.97)
        // 眉や髪の境目。
        let edge = Picture(64, 64) { x, _ in x < 32 ? [0.15, 0.1, 0.08, 1] : [0.88, 0.70, 0.60, 1] }
        let after = try beautify(edge, beauty)
        #expect(near(after[28, 32], edge[28, 32], 0.03) && near(after[35, 32], edge[35, 32], 0.03))
    }

    @Test func 強さが0なら計算ごと外す() {
        #expect(BeautyPlan(strength: 0, cap: .full) == nil)
        #expect(item().smoothingSize(canvasW: 100, canvasH: 100) == nil)
    }
}
