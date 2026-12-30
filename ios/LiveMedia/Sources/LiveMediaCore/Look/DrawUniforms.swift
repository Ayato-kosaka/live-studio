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

/// 合成の計算に渡す数。並びは `Look.h` の `DrawUniforms` と同じ（4つずつの Float だけなので、詰め物は無い）。
public struct DrawUniforms: Equatable, Sendable {
    public var position0, position1: SIMD4<Float>
    public var uv0, uv1: SIMD4<Float>
    public var color0, color1, color2: SIMD4<Float>
    public var look: SIMD4<Float>
    public var size: SIMD4<Float>
    public var yuvRange: SIMD4<Float>
    public var yuvMatrix: SIMD4<Float>
    public var step: SIMD4<Float>

    /// `position` は四角（顔のまわりなら、顔の中の長さ）→ 画面の位置、`uv` は → 絵の中の位置。
    /// `yuv` が nil なら、色のそろった1枚の絵。
    public init(position: Affine, uv: Affine, color: ColorStage? = nil, yuv: YuvLayout? = nil) {
        (position0, position1) = Self.rows(position)
        (uv0, uv1) = Self.rows(uv)
        let rows = color?.adjust?.rows ?? [[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0]]
        (color0, color1, color2) = (SIMD4(rows[0]), SIMD4(rows[1]), SIMD4(rows[2]))
        look = SIMD4(color?.adjust?.lift ?? 0, color?.filterAmount ?? 0, 1, 0)
        size = .zero
        yuvRange = yuv?.fullRange == false ? SIMD4(255.0 / 219, 16.0 / 255, 255.0 / 224, 0) : SIMD4(1, 0, 1, 0)
        yuvMatrix = yuv?.isBt601 == true ? SIMD4(1.402, -0.344_136, -0.714_136, 1.772) : SIMD4(1.5748, -0.187_324, -0.468_124, 1.8556)
        step = .zero
    }

    /// 貼り付け1つを描く。
    public init(_ item: DrawItem, color: ColorStage?, yuv: YuvLayout?) {
        self.init(position: item.position, uv: item.uv, color: color, yuv: yuv)
        look.z = item.opacity
        look.w = item.cornerRadius
        size = SIMD4(item.width, item.height, 0, 0)
    }

    /// 絵の一部を、1辺 `size` 画素に縮めて写す。
    public init(copying uv: Affine, to position: Affine = .fullscreen, size: Int, yuv: YuvLayout?) {
        self.init(position: position, uv: uv, yuv: yuv)
        step = SIMD4(uv.ax, uv.ay, uv.bx, uv.by) / Float(size)
    }

    /// 肌の上の広いぼかしの、横（または縦）の1回。
    public init(blurringDown: Bool) {
        self.init(position: .fullscreen, uv: .identity)
        // ぼかしの1歩。四角の幅に対する割合。
        let spread: Float = 0.0078
        step = blurringDown ? SIMD4(0, spread, 0, 0) : SIMD4(spread, 0, 0, 0)
    }

    private static func rows(_ a: Affine) -> (SIMD4<Float>, SIMD4<Float>) { (SIMD4(a.ax, a.bx, a.cx, 0), SIMD4(a.ay, a.by, a.cy, 0)) }
}
