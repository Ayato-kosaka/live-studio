import Foundation

/// 頭の向き。標準の顔を、回す・大きさを変える・ずらすだけで、取れた点に一番近く重ねたときの答え。
/// 点の座標は x が右、y が下、z が奥。標準の顔も同じ向きに直してから使う。
struct HeadPose: Sendable {
    /// 行ごと。標準の顔の向き → 絵の向き。
    let rows: [SIMD3<Float>]
    let scale: Float
    let shift: SIMD3<Float>

    /// 左右の向き。0 が正面で、写っている人の左を向くと正。度。
    var yawDeg: Float { degrees(atan2(Double(-rows[0].z), Double(rows[2].z))) }
    var pitchDeg: Float { degrees(asin(min(max(Double(rows[1].z), -1), 1))) }
    var rollDeg: Float { degrees(atan2(Double(rows[1].x), Double(rows[1].y))) }

    /// 頭の横・縦・奥の軸を、絵の上に写したもの。
    func axis(_ i: Int) -> SIMD3<Float> { SIMD3(rows[0][i], rows[1][i], rows[2][i]) }

    /// 標準の顔の中の位置（cm。y は上、z は手前）を絵の上へ。奥行きは捨てる（弱い遠近）。
    func map(_ p: SIMD3<Float>) -> SIMD2<Float> {
        let q = Self.turned(p)
        return shift.xy + scale * SIMD2((rows[0] * q).sum(), (rows[1] * q).sum())
    }

    private func degrees(_ radians: Double) -> Float { Float(radians * 180 / .pi) }

    private static func turned(_ p: SIMD3<Float>) -> SIMD3<Float> { SIMD3(p.x, -p.y, -p.z) }

    /// Horn の方法（四元数の固有ベクトル）で解く。
    init(fitting points: [SIMD3<Float>], to mesh: FaceMesh) {
        let use = FacePoint.rigid
        func model(_ i: Int) -> SIMD3<Double> { SIMD3<Double>(Self.turned(mesh.shape[i])) }
        func seen(_ i: Int) -> SIMD3<Double> { SIMD3<Double>(points[i]) }
        let a = use.reduce(SIMD3<Double>.zero) { $0 + model($1) / Double(use.count) }
        let b = use.reduce(SIMD3<Double>.zero) { $0 + seen($1) / Double(use.count) }
        // m[r][c] = Σ 標準の顔の r × 取れた点の c
        var m = [SIMD3<Double>](repeating: .zero, count: 3)
        var (spreadA, spreadB) = (0.0, 0.0)
        for i in use {
            let (p, q) = (model(i) - a, seen(i) - b)
            spreadA += (p * p).sum()
            spreadB += (q * q).sum()
            for r in 0..<3 { m[r] += p[r] * q }
        }
        let q = Self.largestEigenvector([
            [m[0][0] + m[1][1] + m[2][2], m[1][2] - m[2][1], m[2][0] - m[0][2], m[0][1] - m[1][0]],
            [m[1][2] - m[2][1], m[0][0] - m[1][1] - m[2][2], m[0][1] + m[1][0], m[2][0] + m[0][2]],
            [m[2][0] - m[0][2], m[0][1] + m[1][0], -m[0][0] + m[1][1] - m[2][2], m[1][2] + m[2][1]],
            [m[0][1] - m[1][0], m[2][0] + m[0][2], m[1][2] + m[2][1], -m[0][0] - m[1][1] + m[2][2]],
        ])
        let (w, x, y, z) = (q[0], q[1], q[2], q[3])
        let r: [SIMD3<Double>] = [
            SIMD3(w * w + x * x - y * y - z * z, 2 * (x * y - w * z), 2 * (x * z + w * y)),
            SIMD3(2 * (x * y + w * z), w * w - x * x + y * y - z * z, 2 * (y * z - w * x)),
            SIMD3(2 * (x * z - w * y), 2 * (y * z + w * x), w * w - x * x - y * y + z * z),
        ]
        rows = r.map { SIMD3<Float>($0) }
        scale = Float((spreadB / spreadA).squareRoot())
        let k = (spreadB / spreadA).squareRoot()
        shift = SIMD3<Float>(b - k * SIMD3((r[0] * a).sum(), (r[1] * a).sum(), (r[2] * a).sum()))
    }

    /// 対称 4x4 のヤコビ法。
    private static func largestEigenvector(_ from: [[Double]]) -> [Double] {
        var s = from
        var v = (0..<4).map { i in (0..<4).map { $0 == i ? 1.0 : 0 } }
        for _ in 0..<12 {
            for p in 0..<3 {
                for q in p + 1..<4 where abs(s[p][q]) >= 1e-12 {
                    let theta = (s[q][q] - s[p][p]) / (2 * s[p][q])
                    let t = (theta >= 0 ? 1.0 : -1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
                    let c = 1 / (t * t + 1).squareRoot()
                    let n = t * c
                    for k in 0..<4 { (s[k][p], s[k][q]) = (c * s[k][p] - n * s[k][q], n * s[k][p] + c * s[k][q]) }
                    for k in 0..<4 {
                        (s[p][k], s[q][k]) = (c * s[p][k] - n * s[q][k], n * s[p][k] + c * s[q][k])
                        (v[k][p], v[k][q]) = (c * v[k][p] - n * v[k][q], n * v[k][p] + c * v[k][q])
                    }
                }
            }
        }
        let best = (0..<4).max { s[$0][$0] < s[$1][$1] }!
        return (0..<4).map { v[$0][best] }
    }
}
