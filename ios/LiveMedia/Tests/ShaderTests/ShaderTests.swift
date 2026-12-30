import LiveCore
@testable import LiveMediaCore
import ShaderHarness
import Testing

private final class NoImage: MediaImage {
    let width = 1
    let height = 1
}

private func item(
    uv: Affine = .identity, position: Affine = .fullscreen, opacity: Float = 1, size: (Float, Float) = (32, 32), radius: Float = 0
) -> DrawItem {
    DrawItem(
        image: NoImage(), position: position, uv: uv, opacity: opacity, isVideo: true, width: size.0, height: size.1, cornerRadius: radius
    )
}

private func draw(
    _ kind: HarnessKind, _ uniforms: DrawUniforms, _ flags: HarnessFlags, _ textures: [Picture], onto target: Picture
) {
    CpuRenderer.call(kind, flags, draw: uniforms, Dictionary(uniqueKeysWithValues: textures.enumerated().map { ($0, $1) }), onto: [target])
}

private func flags(isYuv: Bool = false, hasColor: Bool = false, isRounded: Bool = false) -> HarnessFlags {
    var flags = HarnessFlags()
    (flags.isYuv, flags.hasColor, flags.isRounded) = (isYuv, hasColor, isRounded)
    return flags
}

private func near(_ a: [Float], _ b: [Float], _ tolerance: Float = 4e-3) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= tolerance } }

// 切り替えの旗を1組しか持たないので、1つずつ動かす。
@Suite(.serialized)
struct ShaderTests {
    private func black(_ side: Int = 32) -> Picture { Picture(side, side) { _, _ in [0, 0, 0, 1] } }

    @Test func 渡す数の大きさがシェーダーの側と同じ() {
        #expect(MemoryLayout<DrawUniforms>.size == Int(harness_draw_uniforms_size()))
        #expect(MemoryLayout<DrawUniforms>.stride == Int(harness_draw_uniforms_size()))
        #expect(MemoryLayout<FaceUniforms>.size == Int(harness_face_uniforms_size()))
        #expect(MemoryLayout<FaceUniforms>.stride == Int(harness_face_uniforms_size()))
    }

    @Test func 絵は左上から右下へそのまま写り_濃さが掛かる() {
        let source = Picture(32, 32) { x, y in [Float(x) / 32, Float(y) / 32, 0, 1] }
        let out = black()
        draw(HarnessPicture, DrawUniforms(item(opacity: 0.5), color: nil, yuv: nil), HarnessFlags(), [source], onto: out)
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
            let out = black()
            draw(HarnessVideo, DrawUniforms(item(uv: Geometry.crop(shape, layerW: 32, layerH: 32)), color: nil, yuv: nil), HarnessFlags(), [source], onto: out)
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
            let out = black(4)
            draw(
                HarnessVideo, DrawUniforms(item(), color: nil, yuv: YuvLayout(fullRange: fullRange, isBt601: is601)),
                flags(isYuv: true), [luma, chroma], onto: out
            )
            #expect(near(out[1, 1], rgb, 5e-3), "\(rgb) → \(out[1, 1])")
        }
    }

    @Test func 色の調整はSwiftの式と同じ値になる() throws {
        let stage = try #require(ColorStage(EffectSettings(brightness: 0.4, contrast: -0.3, saturation: 0.7, warmth: 0.5)))
        let color = try #require(stage.adjust)
        let source = Picture(8, 8) { x, y in [Float(x) / 7, Float(y) / 7, 0.4, 1] }
        let out = black(8)
        draw(
            HarnessVideo, DrawUniforms(item(), color: stage, yuv: nil),
            flags(hasColor: true), [source], onto: out
        )
        for (x, y) in [(0, 0), (3, 5), (7, 7), (6, 1)] { #expect(near(out[x, y], color.apply(source[x, y]), 5e-3)) }
    }

    @Test func 角は丸く抜け_真ん中は残る() {
        let source = Picture(8, 8) { _, _ in [1, 1, 1, 1] }
        let out = black(64)
        draw(
            HarnessVideo, DrawUniforms(item(size: (64, 64), radius: 32), color: nil, yuv: nil),
            flags(isRounded: true), [source], onto: out
        )
        #expect(near(out[0, 0], [0, 0, 0, 1]) && near(out[8, 8], [0, 0, 0, 1]))
        #expect(near(out[32, 32], [1, 1, 1, 1]) && near(out[1, 32], [1, 1, 1, 1], 0.05))
    }

    @Test func フィルターは_式を直に掛けたのと同じ色になる() throws {
        let source = Picture(8, 8) { x, y in [Float(x) / 7, Float(y) / 7, 0.4, 1] }
        for filter in ColorFilters.all {
            let color = try #require(ColorStage(EffectSettings { $0.filter = FilterChoice(filter.id, amount: 0.5) }))
            let out = black(8)
            CpuRenderer.call(HarnessVideo, CpuRenderer.flags(color), draw: DrawUniforms(item(), color: color, yuv: nil), [0: source], cube: color.filter, onto: [out])
            for (x, y) in [(0, 0), (3, 5), (7, 7), (6, 1)] {
                let from = source[x, y]
                let to = filter.apply(SIMD3(from[0], from[1], from[2]))
                #expect(near(out[x, y], (0..<3).map { (from[$0] + to[$0]) / 2 }, 0.012), "\(filter.id) \(from)")
            }
        }
    }
}
