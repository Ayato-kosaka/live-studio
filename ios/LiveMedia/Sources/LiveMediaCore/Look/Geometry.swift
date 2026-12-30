import Foundation
import LiveCore

/// 平面の写し方。x' = ax·x + bx·y + cx、y' = ay·x + by·y + cy。
///
/// 貼り付けの中の位置も、絵の中の位置も、いつも左上が (0, 0)、右下が (1, 1)。画面の位置だけは Metal の流儀（中央が 0、上が +1）。
public struct Affine: Equatable, Sendable {
    public var ax, bx, cx: Float
    public var ay, by, cy: Float

    public init(ax: Float, bx: Float, cx: Float, ay: Float, by: Float, cy: Float) {
        self.ax = ax
        self.bx = bx
        self.cx = cx
        self.ay = ay
        self.by = by
        self.cy = cy
    }

    public static let identity = Affine(ax: 1, bx: 0, cx: 0, ay: 0, by: 1, cy: 0)
    /// 四角いっぱい → 画面全体。
    public static let fullscreen = Affine(ax: 2, bx: 0, cx: -1, ay: 0, by: -2, cy: 1)

    public func map(_ x: Float, _ y: Float) -> (x: Float, y: Float) { (ax * x + bx * y + cx, ay * x + by * y + cy) }

    /// 先に `first`、続けて自分。
    public func after(_ first: Affine) -> Affine {
        let (cx, cy) = map(first.cx, first.cy)
        return Affine(
            ax: ax * first.ax + bx * first.ay, bx: ax * first.bx + bx * first.by, cx: cx,
            ay: ay * first.ax + by * first.ay, by: ay * first.bx + by * first.by, cy: cy
        )
    }

    /// 計算の端数を除いて同じか。
    func isNear(_ other: Affine) -> Bool {
        zip([ax, bx, cx, ay, by, cy], [other.ax, other.bx, other.cx, other.ay, other.by, other.cy]).allSatisfy { abs($0 - $1) < 1e-4 }
    }

    /// 逆の写し方。広さを持たない写し方には使わない。
    public var inverse: Affine {
        let d = ax * by - bx * ay
        return Affine(ax: by / d, bx: -bx / d, cx: (bx * cy - by * cx) / d, ay: -ay / d, by: ax / d, cy: (ay * cx - ax * cy) / d)
    }
}

/// 貼り付けの中の範囲。
public struct ContentRect: Equatable, Sendable {
    public var x, y, width, height: Float

    public init(x: Float, y: Float, width: Float, height: Float) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let full = ContentRect(x: 0, y: 0, width: 1, height: 1)

    /// 縦横比を保って `frame` に収める（はみ出さない）。
    public static func fitInside(contentW: Int, contentH: Int, frame: Frame, canvasW: Int, canvasH: Int) -> ContentRect {
        let frameAspect = frame.width * Float(canvasW) / (frame.height * Float(canvasH))
        let aspect = Float(contentW) / Float(contentH)
        if aspect > frameAspect {
            let h = frameAspect / aspect
            return ContentRect(x: 0, y: (1 - h) / 2, width: 1, height: h)
        }
        let w = aspect / frameAspect
        return ContentRect(x: (1 - w) / 2, y: 0, width: w, height: 1)
    }

    /// 中身の縦横比を保って `frame` に収めた置き場所。中心と回転は変わらない。
    public static func fittedFrame(contentW: Int, contentH: Int, frame: Frame, canvasW: Int, canvasH: Int) -> Frame {
        let inner = fitInside(contentW: contentW, contentH: contentH, frame: frame, canvasW: canvasW, canvasH: canvasH)
        var out = frame
        out.x += inner.x * frame.width
        out.y += inner.y * frame.height
        out.width *= inner.width
        out.height *= inner.height
        return out
    }
}

/// 届く絵の形。
public struct SourceShape: Equatable, Sendable {
    /// 届いたままの大きさ（立てる前）。
    public var width, height: Int
    /// 正しく立てるために、時計回りに何度回すか（0・90・180・270）。
    public var rotationDeg: Int
    /// 左右を反転して見せる。
    public var mirrored: Bool

    public init(width: Int, height: Int, rotationDeg: Int = 0, mirrored: Bool = false) {
        self.width = max(1, width)
        self.height = max(1, height)
        self.rotationDeg = ((rotationDeg % 360) + 360) % 360
        self.mirrored = mirrored
    }

    /// 立てたあとの大きさ。
    public var upright: (width: Int, height: Int) { rotationDeg % 180 == 90 ? (height, width) : (width, height) }
}

public enum Geometry {
    /// 貼り付けを画面のどこに描くか。貼り付けの中の位置 → 画面の位置。
    /// 回転は、`content` ではなく `frame` の中心を軸に時計回り。画素の上で回すので、縦長の画面でも形がゆがまない。
    public static func placement(_ frame: Frame, canvasW: Int, canvasH: Int, content: ContentRect = .full, scale: Float = 1) -> Affine {
        let (w, h) = (Float(canvasW), Float(canvasH))
        let (fw, fh) = (frame.width * w, frame.height * h)
        let (cx, cy) = (frame.x * w + fw / 2, frame.y * h + fh / 2)
        let rad = frame.rotationDeg * .pi / 180
        let (cosA, sinA) = (cos(rad) * scale, sin(rad) * scale)
        // 中心からの位置（画素・下向き）: lx = lx0 + u·cw、ly = ly0 + v·ch
        let (lx0, ly0) = ((content.x - 0.5) * fw, (content.y - 0.5) * fh)
        let (cw, ch) = (content.width * fw, content.height * fh)
        // X = cx + lx·cos − ly·sin、Y = cy + lx·sin + ly·cos（画素・下向き）
        return Affine(
            ax: 2 / w * cosA * cw, bx: -2 / w * sinA * ch, cx: 2 / w * (cx + lx0 * cosA - ly0 * sinA) - 1,
            ay: -2 / h * sinA * cw, by: -2 / h * cosA * ch, cy: 1 - 2 / h * (cy + lx0 * sinA + ly0 * cosA)
        )
    }

    /// 絵のどこを使うか。貼り付けの中の位置 → 届いたままの絵の中の位置。枠を満たすように、はみ出す側を切り落とす。
    public static func crop(_ source: SourceShape, layerW: Float, layerH: Float) -> Affine {
        let (w, h) = source.upright
        let sourceAspect = Float(w) / Float(h)
        let layerAspect = layerW / layerH
        let sx = min(1, layerAspect / sourceAspect) * (source.mirrored ? -1 : 1)
        let sy = min(1, sourceAspect / layerAspect)
        // 立てた絵の中心からの位置 (X, Y) = ((u − ½)·sx, (v − ½)·sy) を、回す前の位置へ。
        return switch source.rotationDeg {
        case 90: Affine(ax: 0, bx: sy, cx: 0.5 - sy / 2, ay: -sx, by: 0, cy: 0.5 + sx / 2)
        case 180: Affine(ax: -sx, bx: 0, cx: 0.5 + sx / 2, ay: 0, by: -sy, cy: 0.5 + sy / 2)
        case 270: Affine(ax: 0, bx: -sy, cx: 0.5 + sy / 2, ay: sx, by: 0, cy: 0.5 - sx / 2)
        default: Affine(ax: sx, bx: 0, cx: 0.5 - sx / 2, ay: 0, by: sy, cy: 0.5 - sy / 2)
        }
    }

    /// 出来上がりの画の1点に映っているのが、届いたままの絵のどこか。貼り付けの外なら、いちばん近い端。
    ///
    /// `AVCaptureDevice.focusPointOfInterest` は、届いたままの絵の左上を (0, 0) とするので、これをそのまま渡せる。
    public static func sourcePoint(
        _ source: SourceShape, frame: Frame, canvasW: Int, canvasH: Int, x: Float, y: Float
    ) -> (x: Float, y: Float) {
        let (w, h) = (frame.width * Float(canvasW), frame.height * Float(canvasH))
        let dx = x * Float(canvasW) - (frame.x * Float(canvasW) + w / 2)
        let dy = y * Float(canvasH) - (frame.y * Float(canvasH) + h / 2)
        let rad = frame.rotationDeg * .pi / 180
        let u = (dx * cos(rad) + dy * sin(rad)) / w + 0.5
        let v = (dy * cos(rad) - dx * sin(rad)) / h + 0.5
        return crop(source, layerW: w, layerH: h).map(min(max(u, 0), 1), min(max(v, 0), 1))
    }

    /// 配信の向き（途中で変えない）と端末の傾きから、カメラの絵を何度回すかを決める。
    ///
    /// `levelAngle` は OS が知らせる「水平に立つ角度」。配信の向きと合っていればそれを使う。合わないとき（端末を寝かせた・
    /// 一瞬回った）は直前の値を保つ。端末を回しただけで配信の絵が横倒しにならないように。
    public static func cameraRotation(landscape: Bool, levelAngle: Int, previous: Int?) -> Int {
        let angle = ((levelAngle % 360) + 360) % 360
        if angle % 180 == (landscape ? 0 : 90) { return angle }
        return previous ?? (landscape ? 0 : 90)
    }

    /// 配信の大きさ。符号化器は偶数しか受け取らない。
    public static func canvas(_ resolution: Resolution, _ orientation: Orientation) -> (width: Int, height: Int) {
        orientation == .landscape ? (resolution.longSide, resolution.shortSide) : (resolution.shortSide, resolution.longSide)
    }
}
