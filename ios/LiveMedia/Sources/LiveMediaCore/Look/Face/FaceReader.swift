import Foundation

/// 肌と唇の色の実測（0〜1）。顔ごとに測るので、肌の色や照明を決めつけない。
struct FaceColors: Equatable, Sendable {
    var skin: SIMD3<Float>
    var lip: SIMD3<Float>
    /// 上下の唇の間の線の濃さ。
    var mouthLine: Float = 1
    /// 目のまわりの肌が見えている割合。絵の左側・右側。
    var eyesSeen = SIMD2<Float>(1, 1)
}

/// 1回の検出で分かった顔1つ。`points` は立てた元の絵の画素（奥行きも同じ長さ）。`trackId` が負なら新しい顔。
struct FaceSample: Sendable {
    var trackId: Int
    var points: [SIMD3<Float>]
    var presence: Float
    var colors: FaceColors
}

/// 1つのコマを調べた結果。
struct FaceReport: Sendable {
    var atNs: Int64
    var samples: [FaceSample]
    /// 新しい顔を探したときだけ。
    var boxes: [FaceBox]?
}

/// 1つのコマから切り抜いた小さい絵。1辺 256 の枠を縦に並べ、最後に顔を探す用の 128 の枠が付く。
struct FaceSheet: Sendable {
    var atNs: Int64
    /// 番号（負は新しい顔）と切り抜いた場所。
    var faces: [(id: Int, roi: Roi)]
    /// 顔を探す用の切り抜き。このコマで探さないなら nil。
    var searched: Roi?

    static let width = FaceNetShape.meshSize
    static let maxFaces = 3
    static let maxRows = maxFaces * FaceNetShape.meshSize + FaceNetShape.detectSize

    var rows: Int { faces.count * FaceNetShape.meshSize + (searched == nil ? 0 : FaceNetShape.detectSize) }
}

/// 小さい絵をモデルにかけ、元の絵の座標に直す。映像を扱わない列で動く。状態を持つのは入れ物だけ。
final class FaceReader {
    private let nets: any FaceNets
    private var points = [Float](repeating: 0, count: FaceMesh.points * 3)
    private var boxes = [Float](repeating: 0, count: FaceNetShape.boxes * FaceNetShape.boxValues)
    private var scores = [Float](repeating: 0, count: FaceNetShape.boxes)

    init(_ nets: any FaceNets) { self.nets = nets }

    /// `pixels` は RGBA、上の行から、1行 `FaceSheet.width` 画素。
    func read(_ sheet: FaceSheet, _ pixels: [UInt8]) throws -> FaceReport {
        let samples = try sheet.faces.enumerated().map { index, face in
            let cell = Cell(pixels: pixels, row: index * FaceNetShape.meshSize)
            let presence = try nets.landmarks(cell.input(FaceNetShape.meshSize, scale: 1 / 255, offset: 0), points: &points)
            let size = Float(FaceNetShape.meshSize)
            let found = (0..<FaceMesh.points).map { SIMD3(points[$0 * 3], points[$0 * 3 + 1], points[$0 * 3 + 2]) }
            let placed = found.map { SIMD3(face.roi.at($0.x / size, $0.y / size), $0.z / size * face.roi.size) }
            return FaceSample(trackId: face.id, points: placed, presence: presence, colors: cell.measure(found.map(\.xy)))
        }
        let found = try sheet.searched.map { from in
            let cell = Cell(pixels: pixels, row: sheet.faces.count * FaceNetShape.meshSize)
            try nets.detect(cell.input(FaceNetShape.detectSize, scale: 2 / 255, offset: -1), boxes: &boxes, scores: &scores)
            return FaceBoxes.decode(boxes, scores, from: from, limit: FaceSheet.maxFaces)
        }
        return FaceReport(atNs: sheet.atNs, samples: samples, boxes: found)
    }

    /// 並べた絵のうちの1枚。
    private struct Cell {
        let pixels: [UInt8]
        let row: Int

        private static let side = FaceNetShape.meshSize
        private static let skin = [50, 280, 205, 425, 117, 346, 151, 108, 337, 199, 187, 411]
        private static let rightEye = [27, 28, 56, 230, 229, 119, 118, 65, 52]
        private static let leftEye = [257, 258, 286, 450, 449, 348, 347, 295, 282]
        private static let mouth = [(13, 14), (82, 87), (312, 317), (81, 178), (311, 402)]
        private static let lip = [(0, 13), (37, 82), (267, 312), (17, 14), (84, 87), (314, 317), (40, 80), (270, 310), (91, 88), (321, 318)]

        /// モデルに渡す並び。
        func input(_ size: Int, scale: Float, offset: Float) -> [Float] {
            [Float](unsafeUninitializedCapacity: size * size * 3) { out, count in
                pixels.withUnsafeBufferPointer { from in
                    var n = 0
                    for y in 0..<size {
                        var at = (row + y) * Self.side * 4
                        for _ in 0..<size {
                            for k in 0..<3 { out[n + k] = Float(from[at + k]) * scale + offset }
                            n += 3
                            at += 4
                        }
                    }
                    count = n
                }
            }
        }

        /// 色を、点のまわりの明るさの順位で、真ん中より少し上だけを平均して決める。てかり・ほくろ・前髪に引っぱられない。
        func measure(_ points: [SIMD2<Float>]) -> FaceColors {
            let skin = middle(Self.skin.map { points[$0] })
            func seen(_ around: [Int]) -> Float {
                let good = around.count { i in
                    let c = middle([points[i]])
                    let ratio = luma(c) / max(luma(skin), 0.03)
                    let shift = c / max(c.sum(), 0.05) - skin / max(skin.sum(), 0.05)
                    return (0.42...1.7).contains(ratio) && abs(shift.x) + abs(shift.z) < 0.11
                }
                return Float(good) / Float(around.count)
            }
            return FaceColors(
                skin: skin, lip: middle(Self.lip.map { (points[$0.0] + points[$0.1]) / 2 }), mouthLine: mouthLine(points),
                eyesSeen: SIMD2(seen(Self.rightEye), seen(Self.leftEye))
            )
        }

        /// 上下の唇の間の暗い線の濃さ。手やマイクの上に点が乗っているときは、線が無い。
        private func mouthLine(_ points: [SIMD2<Float>]) -> Float {
            let sum = Self.mouth.reduce(Float(0)) { sum, pair in
                let p = (points[pair.0] + points[pair.1]) / 2
                let rows = (-7...7).map { luma(at(Int(p.x), Int(p.y) + $0)) }
                // 唇の膨らみやゆるい陰では反応しないよう、両わきとの差で見る。
                let dark = (4...10).map { rows[$0] - min(rows[$0 - 4], rows[$0 + 4]) }.min()!
                return sum - dark / max(0.05, rows.reduce(0, +) / Float(rows.count))
            }
            return sum / Float(Self.mouth.count)
        }

        private func at(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let i = ((row + min(max(y, 0), Self.side - 1)) * Self.side + min(max(x, 0), Self.side - 1)) * 4
            return SIMD3(Float(pixels[i]), Float(pixels[i + 1]), Float(pixels[i + 2])) / 255
        }

        private func middle(_ places: [SIMD2<Float>]) -> SIMD3<Float> {
            var found: [SIMD3<Float>] = []
            for p in places {
                for dy in stride(from: -2, through: 2, by: 2) {
                    for dx in stride(from: -2, through: 2, by: 2) {
                        let (x, y) = (Int(p.x) + dx, Int(p.y) + dy)
                        if (0..<Self.side).contains(x), (0..<Self.side).contains(y) { found.append(at(x, y)) }
                    }
                }
            }
            if found.isEmpty { return SIMD3(0.5, 0.4, 0.35) }
            found.sort { luma($0) < luma($1) }
            let core = found[found.count / 2..<max(found.count * 17 / 20, found.count / 2 + 1)]
            return core.reduce(.zero, +) / Float(core.count)
        }
    }
}
