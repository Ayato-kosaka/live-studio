/// 映像の画素の並び。
public struct YuvLayout: Equatable, Sendable {
    /// 画素の値が 0〜255 の全部を使うか（false なら 16〜235）。
    public var fullRange: Bool
    /// 色の作り方。HD は BT.709、それより小さい古い映像は BT.601。
    public var isBt601: Bool

    public init(fullRange: Bool, isBt601: Bool = false) {
        self.fullRange = fullRange
        self.isBt601 = isBt601
    }
}

/// 合成の計算に渡す数。並びは `Compose.metal` の `DrawUniforms` と同じ（4つずつの Float だけなので、詰め物は無い）。
public struct DrawUniforms: Equatable, Sendable {
    public var position0, position1: SIMD4<Float>
    public var uv0, uv1: SIMD4<Float>
    public var color0, color1, color2: SIMD4<Float>
    public var look: SIMD4<Float>
    public var size: SIMD4<Float>
    public var yuvRange: SIMD4<Float>
    public var yuvMatrix: SIMD4<Float>
    public var step: SIMD4<Float>

    /// 貼り付け1つを描く。`yuv` が nil なら、色のそろった1枚の絵。
    public init(_ item: DrawItem, color: ColorAdjust?, yuv: YuvLayout?) {
        (position0, position1) = Self.rows(item.position)
        (uv0, uv1) = Self.rows(item.uv)
        let rows = color?.rows ?? [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]]
        (color0, color1, color2) = (SIMD4(rows[0]), SIMD4(rows[1]), SIMD4(rows[2]))
        look = SIMD4(color?.lift ?? 0, item.beauty?.mix ?? 0, item.opacity, item.cornerRadius)
        size = SIMD4(item.width, item.height, 0, 0)
        yuvRange = yuv?.fullRange == false ? SIMD4(255.0 / 219, 16.0 / 255, 255.0 / 224, 0) : SIMD4(1, 0, 1, 0)
        yuvMatrix = yuv?.isBt601 == true ? SIMD4(1.402, -0.344_136, -0.714_136, 1.772) : SIMD4(1.5748, -0.187_324, -0.468_124, 1.8556)
        step = .zero
    }

    /// 美肌の下ごしらえ。`width`×`height` の描き先いっぱいに、その貼り付けの絵を描く。
    public init(smoothing item: DrawItem, width: Int, height: Int, yuv: YuvLayout?) {
        self.init(item, color: nil, yuv: yuv)
        (position0, position1) = Self.rows(.fullscreen)
        // 解像度を落としても、顔に対するぼかしの広さが変わらないように、短辺540を基準にする。
        let spread = Float(min(width, height)) / 540
        step = SIMD4(item.uv.ax / Float(width), item.uv.ay / Float(width), item.uv.bx / Float(height), item.uv.by / Float(height)) * spread
    }

    private static func rows(_ a: Affine) -> (SIMD4<Float>, SIMD4<Float>) { (SIMD4(a.ax, a.bx, a.cx, 0), SIMD4(a.ay, a.by, a.cy, 0)) }
}

extension DrawItem {
    /// 美肌の下ごしらえの大きさ。
    public func smoothingSize(canvasW: Int, canvasH: Int) -> (width: Int, height: Int)? {
        guard let beauty else { return nil }
        func side(_ v: Float, _ limit: Int) -> Int { min(max(Int(v / Float(beauty.downscale)), 16), limit) }
        return (side(width, canvasW), side(height, canvasH))
    }
}
