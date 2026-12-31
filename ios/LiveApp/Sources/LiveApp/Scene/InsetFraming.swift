import LiveCore

// もう1つのカメラの小窓の、形・大きさ・位置の決まり（`docs/front-inset.md`）。Android の `InsetFraming.kt` と同じ計算。

/// 小窓の形。
public enum PipShape: CaseIterable, Sendable {
    case tall
    case square
    case wide
    case round

    /// 画面の上で見たときの幅 ÷ 高さ。
    public var ratio: Float {
        switch self {
        case .tall: 3 / 4
        case .square, .round: 1
        case .wide: 4 / 3
        }
    }

    var cornerRadius: Float { self == .round ? 1 : 0.15 }

    public var label: String {
        switch self {
        case .tall: "縦長"
        case .square: "四角"
        case .wide: "横長"
        case .round: "丸"
        }
    }
}

/// 小窓の幅。画面の幅に対する割合。
public let pipWidth: ClosedRange<Float> = 0.15...0.6
/// 小窓を出したときの、はじめの幅。
public func firstPipWidth(_ orientation: Orientation) -> Float { NewLayers.pipFrame(orientation).width }

/// 端から空ける幅。画面の短辺に対する割合。
let pipMargin: Float = 0.053
/// 横長の画面では、幅だけで決めると縦にはみ出す。
private let pipMaxHeight: Float = 0.8

extension Orientation {
    fileprivate var aspect: Float { self == .portrait ? 9 / 16 : 16 / 9 }
}

extension Layer.CameraPip {
    public func shape(_ orientation: Orientation) -> PipShape {
        let ratio = frame.width * orientation.aspect / frame.height
        if cornerRadius > 0.9, abs(ratio - 1) < 0.1 { return .round }
        return [PipShape.tall, .square, .wide].min { abs($0.ratio - ratio) < abs($1.ratio - ratio) } ?? .tall
    }

    /// 中心を動かさずに形を替える。幅は保つ。
    public func shaped(_ shape: PipShape, _ orientation: Orientation) -> Self {
        var next = self
        next.frame = frame.pipSized(frame.width, ratio: shape.ratio, orientation)
        next.cornerRadius = shape.cornerRadius
        return next
    }
}

extension Frame {
    /// 中心と縦横比を動かさずに、幅を `width` にする。
    public func pipSized(_ width: Float, _ orientation: Orientation) -> Frame {
        pipSized(width, ratio: self.width * orientation.aspect / height, orientation)
    }

    fileprivate func pipSized(_ width: Float, ratio: Float, _ orientation: Orientation) -> Frame {
        guard width.isFinite else { return self }
        let heightPerWidth = orientation.aspect / ratio
        var next = self
        next.width = min(min(max(width, pipWidth.lowerBound), pipWidth.upperBound), pipMaxHeight / heightPerWidth)
        next.height = next.width * heightPerWidth
        next.x = x + (self.width - next.width) / 2
        next.y = y + (height - next.height) / 2
        return next.pipInside
    }

    /// 指で動かした分だけずらす。画面の外へは出さない。
    public func pipMoved(_ dx: Float, _ dy: Float) -> Frame {
        guard dx.isFinite, dy.isFinite else { return self }
        var next = self
        next.x += dx
        next.y += dy
        return next.pipInside
    }

    private var pipInside: Frame {
        var next = self
        next.x = min(max(x, 0), 1 - width)
        next.y = min(max(y, 0), 1 - height)
        return next
    }

    /// 指を離したときに、端から `pipMargin` の線の近くなら吸い付ける。
    public func pipSnapped(_ orientation: Orientation) -> Frame {
        let long = pipMargin * min(orientation.aspect, 1 / orientation.aspect)
        let portrait = orientation == .portrait
        var next = self
        next.x = Self.snap(x, width, portrait ? pipMargin : long)
        next.y = Self.snap(y, height, portrait ? long : pipMargin)
        return next
    }

    /// 角へ寄せる。
    public func pipCornered(left: Bool, top: Bool, _ orientation: Orientation) -> Frame {
        var next = self
        next.x = left ? 0 : 1 - width
        next.y = top ? 0 : 1 - height
        return next.pipSnapped(orientation)
    }

    private static func snap(_ at: Float, _ size: Float, _ margin: Float) -> Float {
        let far = 1 - margin - size
        return at <= margin * 2 ? margin : at >= far - margin ? far : at
    }
}

extension Scene {
    /// 場面の中の小窓を変える。固定してあれば変えない。
    public func changingPip(_ change: (Layer.CameraPip) -> Layer.CameraPip) -> Scene {
        guard let pip, !pip.locked else { return self }
        return changing(pip.id) { $0 = .cameraPip(change(pip)) }
    }
}
