import Foundation

/// 絵のうち、モデルに渡す正方形。座標は「立てた元の絵」の画素（左上が原点、y は下向き）。
/// `angle` は時計回りのラジアン。
struct Roi: Equatable, Sendable {
    var center: SIMD2<Float>
    var size: Float
    var angle: Float

    static let margin: Float = 1.5

    func at(_ u: Float, _ v: Float) -> SIMD2<Float> { center + SIMD2(u - 0.5, v - 0.5).turned(angle) * size }

    /// 絵の全体が入る正方形。余った所は端の色が延びる。
    static func whole(_ width: Int, _ height: Int) -> Roi {
        Roi(center: SIMD2(Float(width), Float(height)) / 2, size: Float(max(width, height)), angle: 0)
    }

    /// 顔を探す場所。1回に1か所ずつ、順に見る。
    ///
    /// 絵の全体を 128 画素に縮めると、短い辺の 16% より小さい顔（自撮り棒や、離れて置いた端末）は潰れて見つからない。
    /// 全体のあとに、短い辺を1辺とする正方形を長い辺に沿って重ねながら見て、その約半分の大きさまで拾う。
    static func sections(_ width: Int, _ height: Int) -> [Roi] {
        let short = Float(min(width, height))
        let spare = Float(max(width, height)) - short
        // 正方形に近い絵では、全体と変わらない。
        if spare < 0.2 * short { return [whole(width, height)] }
        return [whole(width, height)] + [0.5, 0, 1].map { (along: Float) in
            let at = short / 2 + spare * along
            return Roi(center: width > height ? SIMD2(at, short / 2) : SIMD2(short / 2, at), size: short, angle: 0)
        }
    }

    /// 目を結ぶ線が水平になるように回し、少し広く取る（モデルが覚えた切り方と同じ）。
    init(around points: [SIMD3<Float>]) {
        let eyes = points[FacePoint.leftEyeOuter].xy - points[FacePoint.rightEyeOuter].xy
        angle = atan2(eyes.y, eyes.x)
        var low = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var high = -low
        for p in points[..<FaceMesh.meshPoints] {
            let q = p.xy.turned(-angle)
            low = SIMD2(min(low.x, q.x), min(low.y, q.y))
            high = SIMD2(max(high.x, q.x), max(high.y, q.y))
        }
        center = ((low + high) / 2).turned(angle)
        size = (high - low).max() * Self.margin
    }

    init(center: SIMD2<Float>, size: Float, angle: Float) {
        (self.center, self.size, self.angle) = (center, size, angle)
    }

    /// 同じ顔を指しているか。
    func isSameFace(as other: Roi) -> Bool { length(center - other.center) < 0.3 * min(size, other.size) }
}

extension SIMD2<Float> {
    /// 時計回りに回す（y が下向きの絵の上で）。
    func turned(_ angle: Float) -> SIMD2<Float> {
        let (c, s) = (cos(angle), sin(angle))
        return SIMD2(x * c - y * s, x * s + y * c)
    }
}

/// 見つけた顔1つ。
struct FaceBox: Equatable, Sendable {
    var roi: Roi
    var score: Float
}

/// 顔を探すモデルの生の出力を、顔の枠に直す。モデルの決まった並び（16x16 の2組と 8x8 の6組）に合わせる。
enum FaceBoxes {
    private static let minScore: Float = 0.5
    private static let minOverlap: Float = 0.3

    private static let anchors: [SIMD2<Float>] = {
        var all: [SIMD2<Float>] = []
        for (cells, each) in [(16, 2), (8, 6)] {
            for y in 0..<cells {
                for x in 0..<cells {
                    let center = SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5) / Float(cells)
                    for _ in 0..<each { all.append(center) }
                }
            }
        }
        return all
    }()

    /// `from` は、モデルに渡した切り抜き。強いものから順に返す。
    static func decode(_ boxes: [Float], _ scores: [Float], from: Roi, limit: Int) -> [FaceBox] {
        struct Candidate {
            let center, extent: SIMD2<Float>
            let angle, score: Float

            func overlap(_ other: Candidate) -> Float {
                let (a, b) = (center + extent / 2, other.center + other.extent / 2)
                let (c, d) = (center - extent / 2, other.center - other.extent / 2)
                let shared = max(0, min(a.x, b.x) - max(c.x, d.x)) * max(0, min(a.y, b.y) - max(c.y, d.y))
                return shared / (extent.x * extent.y + other.extent.x * other.extent.y - shared)
            }
        }
        let size = Float(FaceNetShape.detectSize)
        var found: [Candidate] = []
        for i in 0..<FaceNetShape.boxes {
            let score = 1 / (1 + exp(-scores[i].held(-100, 100)))
            if score < minScore { continue }
            let at = i * FaceNetShape.boxValues
            func point(_ k: Int) -> SIMD2<Float> { SIMD2(boxes[at + k], boxes[at + k + 1]) / size + anchors[i] }
            // 4 から右目、6 から左目。
            let eyes = point(6) - point(4)
            found.append(Candidate(
                center: point(0), extent: SIMD2(boxes[at + 2], boxes[at + 3]) / size, angle: atan2(eyes.y, eyes.x), score: score
            ))
        }
        var kept: [Candidate] = []
        // 同じ強さなら、先に並んでいる方。
        for c in found.enumerated().sorted(by: { ($1.element.score, $0.offset) < ($0.element.score, $1.offset) }).map(\.element) {
            if kept.count == limit { break }
            if !kept.contains(where: { $0.overlap(c) > minOverlap }) { kept.append(c) }
        }
        return kept.map {
            FaceBox(roi: Roi(
                center: from.at($0.center.x, $0.center.y), size: $0.extent.max() * from.size * Roi.margin, angle: $0.angle + from.angle
            ), score: $0.score)
        }
    }
}
