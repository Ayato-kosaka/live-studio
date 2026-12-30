import Foundation
import LiveCore

/// 顔の形の補正を「出す所 → 元の絵のどこを見るか」のずれの面にする。
///
/// 輪郭・目・鼻・口の点に行き先を決め、間は、狭い範囲だけに効くなめらかな関数（Wendland）で全部の点を同時に満たすように
/// つなぐ。1か所ずつ丸く押し引きすると、強くしたときに境目と背景がゆがむため。輪郭の外側には動かさない点の輪を置き、
/// 背景は輪郭のすぐ外だけで帳尻を合わせる。
///
/// 座標は顔の中の長さ（顔の幅が 1、傾きを戻したあと。x は右、y は下）。
struct ShapeField {
    /// となりの顔。
    struct Other {
        var center: SIMD2<Float>
        /// その顔の幅を 1 とした自分の大きさ。
        var scale: Float
        /// 効かせている割合。
        var strength: Float
    }

    private struct Control {
        var at: SIMD2<Float>
        /// はじめは行き先のずれ、解いたあとは重み。
        var pull: SIMD2<Float>
    }

    private var controls: [Control] = []

    /// 格子の点ごとのずれ。動かすものが無ければ nil。
    /// `points` は顔の中の座標の点、`pose` はそれに合わせた頭の向き。
    init?(_ shape: FaceShape, _ points: [SIMD3<Float>], _ pose: HeadPose, others: [Other] = [], offsets: inout [SIMD2<Float>]) {
        // 横を向くほど点の位置があいまいになるので、弱めていく。
        let k = 1 - smoothStep(38, 68, abs(pose.yawDeg))
        guard !shape.isNeutral, k > 0 else { return nil }
        place(shape, points, pose, k, others)
        guard solve() else { return nil }
        offsets = ShapeGrid.places.enumerated().map { i, p in sum(p) * ShapeGrid.fades[i] }
        // 点が近すぎて行き先がぶつかると、絵が折り重なる。そうなる手前まで、全体を弱める。
        let tightest = Self.tightest(offsets)
        if tightest < Self.minArea {
            let keep = ((1 - Self.minArea) / (1 - tightest)).held(0, 1)
            for i in offsets.indices { offsets[i] *= keep }
            for i in controls.indices { controls[i].pull *= keep }
        }
    }

    /// 動かした先。飾りを、補正した顔に合わせて置くのに使う。元の位置から、出す位置を探す。
    func forward(_ p: SIMD2<Float>) -> SIMD2<Float> { (0..<4).reduce(p) { at, _ in p - sum(at) } }

    private func sum(_ p: SIMD2<Float>) -> SIMD2<Float> {
        controls.withUnsafeBufferPointer { all in
            var out = SIMD2<Float>.zero
            for c in all {
                let w = Self.kernel(p - c.at)
                if w != 0 { out += w * c.pull }
            }
            return out
        }
    }

    /// 升目1つぶんの元の絵の広さの、いちばん小さい値。1 なら動いていない。0 以下は折り重なり。
    static func tightest(_ field: [SIMD2<Float>]) -> Float {
        var least: Float = 1
        for r in 0..<ShapeGrid.rows.count - 1 {
            for c in 0..<ShapeGrid.columns.count - 1 {
                let a = r * ShapeGrid.columns.count + c
                let across = (field[a + 1] - field[a]) / (ShapeGrid.columns[c + 1] - ShapeGrid.columns[c])
                let down = (field[a + ShapeGrid.columns.count] - field[a]) / (ShapeGrid.rows[r + 1] - ShapeGrid.rows[r])
                least = min(least, (1 + across.x) * (1 + down.y) - down.x * across.y)
            }
        }
        return least
    }

    private mutating func control(_ at: SIMD2<Float>, _ move: SIMD2<Float> = .zero) {
        // 出す側から元を引くので、行き先に置いて、逆向きのずれを持たせる。
        controls.append(Control(at: at + move, pull: -move))
    }

    private mutating func place(_ s: FaceShape, _ p: [SIMD3<Float>], _ pose: HeadPose, _ k: Float, _ others: [Other]) {
        // 頭の横・縦の軸を絵の上に写したもの。横を向くと、横の動きがそのぶん短く写る。
        let (a, b) = (pose.axis(0), pose.axis(1))
        func cm(_ i: Int, _ axis: SIMD3<Float>) -> Float { ((p[i] - pose.shift) * axis).sum() / pose.scale }
        /// 目の高さが 0、あごが 1、額の上が約 -0.47。
        func height(_ i: Int) -> Float { (cm(i, b) + Self.eyeCm) / Self.faceCm }
        func side(_ i: Int) -> Float { cm(i, a) * pose.scale }
        func move(_ i: Int, _ across: Float, _ down: Float) { control(p[i].xy, (across * a.xy + down * b.xy) * k) }

        // 斜めを向いたとき、向こう側の輪郭は目尻と口角のすぐ外にある。同じだけ押すと、そこだけくぼむので、
        // 絵の上に残っている間の広さに合わせて弱める。
        func room(_ contour: Int, _ feature: Int) -> Float {
            let sign: Float = cm(contour, a) < 0 ? -1 : 1
            let real = sign * (cm(contour, a) - cm(feature, a)) * pose.scale
            return smoothStep(0.10, 0.85, sign * (p[contour].x - p[feature].x) / max(real, 0.02))
        }
        let rightRoom = min(room(127, 33), room(58, 61))
        let leftRoom = min(room(356, 263), room(288, 291))

        // 横だけを細くすると、顔が縦に長く見えて小さくならない。鼻の下からあご先までを、口ごと短くする。
        func lift(_ t: Float) -> Float { -Self.slimUp * s.slim * smoothStep(0.30, 1.02, t) }

        // 輪郭
        for i in FacePoint.oval {
            let t = height(i)
            let side = side(i)
            // 横の動きは1本の曲線に足し合わせてから頭打ちにする。別々に押すと、強くしたときに輪郭が波打つ。
            var narrow = Self.slim * s.slim * smoothStep(-1.05, 0.70, t) + Self.jaw * s.jaw * Self.bump(t, 0.60, 0.46)
            narrow += Self.cheekbone * s.cheekbone * Self.bump(t, 0.25, 0.44)
            // 短くするときは先を丸く、長くするときは先を細く。
            narrow += (s.chin < 0 ? -0.09 : -0.04) * s.chin * Self.bump(t, 0.90, 0.34)
            var kept = abs(side) * (1 - Self.softLimit(narrow, Self.maxNarrow))
            // こめかみは目尻に近い。目尻との間が半分より狭くなると、そこだけ絵が詰まる。
            let eye = abs(cm(side < 0 ? FacePoint.rightEyeOuter : FacePoint.leftEyeOuter, a)) * pose.scale
            let room = eye + 0.62 * (abs(side) - eye)
            kept = max(kept, room + (kept - room) * smoothStep(0.10, 0.42, abs(t)))
            let across = (kept - abs(side)) * (side < 0 ? -rightRoom : leftRoom)
            let down = lift(t) - Self.chin * s.chin * smoothStep(0.62, 1, t) + Self.forehead * s.forehead * smoothStep(-0.05, -0.42, t)
            move(i, across, down)
        }
        // 輪郭の外。動かさない輪と、その手前で動きを半分にする輪。
        // 半分の輪が無いと、こめかみの外の髪が輪郭より大きく引き込まれて、頭の形が波打つ。
        for n in stride(from: 0, to: FacePoint.oval.count, by: 2) {
            let at = p[FacePoint.oval[n]].xy
            let out = (at - pose.shift.xy) / max(length(at - pose.shift.xy), 0.2)
            let away = Self.clearance(at, out, others)
            control(at + out * away)
            // 輪郭の点は、出す側から見た向きで持っている。
            control(at + out * away * Self.halfWay, -controls[n].pull * Self.half)
        }
        // 目
        for (eye, outward) in [(FacePoint.rightEye, Float(-1)), (FacePoint.leftEye, 1)] {
            let middle = eye.reduce(SIMD2<Float>.zero) { $0 + p[$1].xy } / Float(eye.count)
            let grow = SIMD2(1 + Self.eyeWide * s.eyeSize, 1 + Self.eyeTall * s.eyeSize)
            let turn = -Self.eyeTilt * s.eyeTilt * outward
            let shift = (Self.eyeApart * s.eyeDistance - 0.012 * s.slim) * outward * a.xy
            for at in eye.map({ p[$0].xy }) + [middle] {
                let d = at - middle
                control(at, ((d * grow).turned(turn) + shift - d) * k)
            }
        }
        for (brow, outward) in [(FacePoint.rightBrow, Float(-1)), (FacePoint.leftBrow, 1)] {
            for i in brow { move(i, outward * Self.eyeApart * s.eyeDistance, 0) }
        }
        for i in FacePoint.underEyes { move(i, 0, 0) }
        // 鼻
        for i in FacePoint.wings { move(i, -side(i) * (Self.noseWing * s.noseWing + Self.slimInner * s.slim), lift(height(i))) }
        for i in FacePoint.bridge { move(i, -side(i) * Self.noseBridge * s.noseBridge, 0) }
        for i in FacePoint.midLine { move(i, 0, lift(height(i))) }
        // 口。輪郭だけを細くすると口が大きく見えるので、少し合わせる。
        let mouth = FacePoint.lips.reduce(SIMD2<Float>.zero) { $0 + p[$1].xy } / Float(FacePoint.lips.count)
        let grow = Self.mouth * s.mouthSize - Self.slimInner * s.slim
        for i in FacePoint.lips {
            let edge: Float = switch i {
            case FacePoint.rightMouth, FacePoint.leftMouth: 1
            case 40, 91, 270, 321: 0.35
            default: 0
            }
            let corner = Self.mouthCorner * s.mouthCorner * edge
            let smile = corner * ((side(i) < 0 ? -0.45 : 0.45) * a.xy - b.xy)
            control(p[i].xy, ((p[i].xy - mouth) * grow + smile + lift(height(i)) * b.xy) * k)
        }
    }

    /// 輪郭の1点から外へ、動かしてよい長さ。となりの顔に近い側では、2人の境目の手前までにする。
    /// 境目まで動かすと、間にある髪が両側へ引かれてとがる。
    private static func clearance(_ at: SIMD2<Float>, _ out: SIMD2<Float>, _ others: [Other]) -> Float {
        others.reduce(ring) { away, other in
            // 0 より大きければ、境目を越えている。
            func over(_ t: Float) -> Float {
                let p = at + out * t
                return length(p) - length(p - other.center) * other.scale + nearBorder
            }
            var t = minRing
            var last = over(t)
            while last < 0, t < ring {
                let next = over(t + step)
                // 刻みの間は比で割り出す。刻みのままだと、2人が動くたびに輪が跳ぶ。
                t += next > 0 ? step * last / (last - next) : step
                last = next
            }
            return min(away, ring + (min(t, ring) - ring) * other.strength)
        }
    }

    /// 全部の点をちょうど満たす重みを、コレスキー分解で解く。
    private mutating func solve() -> Bool {
        let n = controls.count
        var matrix = [Float](repeating: 0, count: n * n)
        return matrix.withUnsafeMutableBufferPointer { a in
            controls.withUnsafeMutableBufferPointer { c in
                for i in 0..<n {
                    for j in 0...i { a[i * n + j] = Self.kernel(c[i].at - c[j].at) }
                    a[i * n + i] += Self.ridge
                }
                for j in 0..<n {
                    var d = a[j * n + j]
                    for m in 0..<j { d -= a[j * n + m] * a[j * n + m] }
                    guard d > 1e-7 else { return false }
                    let root = d.squareRoot()
                    a[j * n + j] = root
                    for i in j + 1..<max(n, j + 1) {
                        var v = a[i * n + j]
                        for m in 0..<j { v -= a[i * n + m] * a[j * n + m] }
                        a[i * n + j] = v / root
                    }
                }
                for i in 0..<n {
                    var sum = c[i].pull
                    for m in 0..<i { sum -= a[i * n + m] * c[m].pull }
                    c[i].pull = sum / a[i * n + i]
                }
                for i in (0..<n).reversed() {
                    var sum = c[i].pull
                    for m in i + 1..<max(n, i + 1) { sum -= a[m * n + i] * c[m].pull }
                    c[i].pull = sum / a[i * n + i]
                }
                return true
            }
        }
    }

    private static func kernel(_ d: SIMD2<Float>) -> Float {
        let d2 = (d * d).sum() / (reach * reach)
        if d2 >= 1 { return 0 }
        let d = d2.squareRoot()
        let q = (1 - d) * (1 - d)
        return q * q * (4 * d + 1)
    }

    /// 小さいうちはそのまま、`limit` に近づくほど伸びにくくする。
    private static func softLimit(_ x: Float, _ limit: Float) -> Float { limit * tanh(x / limit) }

    private static func bump(_ t: Float, _ center: Float, _ width: Float) -> Float {
        let d = ((t - center) / width).held(-1, 1)
        return (1 - d * d) * (1 - d * d)
    }

    // どれも、いちばん強くしたとき（値 1）の量。長さは顔の幅に対する割合。Android の `ShapeField` と同じ値。
    private static let slim: Float = 0.22
    private static let slimUp: Float = 0.080
    private static let jaw: Float = 0.13
    private static let cheekbone: Float = 0.10
    private static let chin: Float = 0.060
    private static let forehead: Float = 0.085
    private static let eyeWide: Float = 0.22
    private static let eyeTall: Float = 0.34
    private static let eyeApart: Float = 0.030
    private static let eyeTilt: Float = 0.17
    private static let noseWing: Float = 0.24
    private static let noseBridge: Float = 0.16
    private static let mouth: Float = 0.18
    private static let mouthCorner: Float = 0.030
    /// 輪郭の細さの頭打ち。ここまでなら、いくつ重ねても顔が崩れない。
    private static let maxNarrow: Float = 0.27
    private static let slimInner: Float = 0.07

    private static let reach: Float = 0.62
    private static let ring: Float = 0.34
    /// となりの顔が近いときの、`ring` のいちばん短い長さと、境目からの余裕。
    private static let minRing: Float = 0.10
    private static let nearBorder: Float = 0.10
    private static let step: Float = 0.04
    /// 動きを半分にする輪の、輪郭からの近さと割合。
    private static let halfWay: Float = 0.50
    private static let half: Float = 0.5
    private static let ridge: Float = 0.004
    private static let minArea: Float = 0.18
    private static let eyeCm: Float = 2.6
    private static let faceCm: Float = 12
}

/// ずれを持つ格子。顔の中は細かく、外は粗く。どの顔でも同じ場所（顔の中の長さ）に置く。
public enum ShapeGrid {
    static let columns = lines(-1.2, -0.56, 0.56, 1.2, 0.036)
    static let rows = lines(-1.25, -0.62, 0.92, 1.45, 0.038)
    /// 左上から横へ順に。
    public static let places = rows.flatMap { y in columns.map { SIMD2($0, y) } }

    /// 端では必ず 0。元の絵とつながる。
    static let fades: [Float] = {
        func fade(_ v: Float, _ lines: [Float]) -> Float { 1 - smoothStep(0.85, 1, max(v / lines.last!, v / lines.first!)) }
        return places.map { fade($0.x, columns) * fade($0.y, rows) }
    }()

    public static let triangles: [UInt16] = (0..<rows.count - 1).flatMap { r in
        (0..<columns.count - 1).flatMap { c in
            let a = r * columns.count + c
            let below = a + columns.count
            return [a, below, a + 1, a + 1, below, below + 1].map(UInt16.init)
        }
    }

    /// 格子の間の値。
    static func sample(_ field: [SIMD2<Float>], _ p: SIMD2<Float>) -> SIMD2<Float> {
        guard p.x > columns.first!, p.x < columns.last!, p.y > rows.first!, p.y < rows.last! else { return .zero }
        let (c, fx) = index(columns, p.x)
        let (r, fy) = index(rows, p.y)
        func row(_ r: Int) -> SIMD2<Float> { field[r * columns.count + c] * (1 - fx) + field[r * columns.count + c + 1] * fx }
        return row(r) * (1 - fy) + row(r + 1) * fy
    }

    /// 何番目の間の、どのあたりか。
    private static func index(_ lines: [Float], _ v: Float) -> (Int, Float) {
        var i = 0
        while i < lines.count - 2, lines[i + 1] < v { i += 1 }
        return (i, ((v - lines[i]) / (lines[i + 1] - lines[i])).held(0, 1))
    }

    private static func lines(_ from: Float, _ denseFrom: Float, _ denseTo: Float, _ to: Float, _ step: Float) -> [Float] {
        func part(_ a: Float, _ b: Float, _ each: Float) -> [Float] {
            let n = Int(((b - a) / each).rounded())
            return (0..<n).map { a + (b - a) * Float($0) / Float(n) }
        }
        return part(from, denseFrom, 0.1) + part(denseFrom, denseTo, step) + part(denseTo, to, 0.1) + [to]
    }
}
