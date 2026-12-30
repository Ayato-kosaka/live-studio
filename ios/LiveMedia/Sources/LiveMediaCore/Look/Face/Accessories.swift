import Foundation

/// 顔に付ける飾り。絵は `tools/beauty/make_accessories.py` で描いた自作のもの。
/// 頭の立体の座標（標準の顔と同じ cm）に置いた面として持ち、頭の向きに合わせて描く。
public struct Accessory: Sendable {
    /// 保存した設定に残るので変えない。
    public let id: String
    let label: String
    public let textureWidth: Int
    public let textureHeight: Int
    let parts: [Part]

    /// 曲がった板1枚。`from`・`to` は絵の中の範囲（左上が原点）。`at` は板の中の位置（0〜1、左上から）→ 頭の中の位置。
    struct Part: Sendable {
        var from: SIMD2<Float>
        var to: SIMD2<Float>
        var columns: Int
        var rows: Int
        /// 板の左右の位置（0〜1）ごとの濃さ。髪の中へ入って見えなくなる端を、宙に浮かせず消す。
        var shown: @Sendable (Float) -> Float = { _ in 1 }
        var at: @Sendable (_ across: Float, _ down: Float) -> SIMD3<Float>

        /// 格子の点。左上から横へ順に。
        var places: [SIMD2<Float>] {
            (0...rows).flatMap { r in (0...columns).map { SIMD2(Float($0) / Float(columns), Float(r) / Float(rows)) } }
        }
    }

    /// 絵の中の位置。頭の中の点と同じ順。
    public var uv: [SIMD2<Float>] { parts.flatMap { part in part.places.map { part.from + (part.to - part.from) * $0 } } }

    public var triangles: [UInt16] {
        var out: [UInt16] = []
        var base = 0
        for part in parts {
            for r in 0..<part.rows {
                for c in 0..<part.columns {
                    let a = base + r * (part.columns + 1) + c
                    let below = a + part.columns + 1
                    out += [a, below, a + 1, a + 1, below, below + 1].map(UInt16.init)
                }
            }
            base += (part.rows + 1) * (part.columns + 1)
        }
        return out
    }
}

public enum Accessories {
    static let all = [
        Accessory(id: "cat", label: "ねこの耳", textureWidth: 1024, textureHeight: 512, parts: [ear(-1), ear(1)]),
        Accessory(id: "glasses", label: "丸めがね", textureWidth: 1024, textureHeight: 512, parts: [front, temple(-1), temple(1)]),
        Accessory(id: "flowers", label: "花かんむり", textureWidth: 1024, textureHeight: 256, parts: [crown]),
    ]

    public static func find(_ id: String?) -> Accessory? { all.first { $0.id == id } }

    private static let earCm: Float = 8.4

    /// 耳1つ。外へ少し倒し、少し外を向ける。
    private static func ear(_ side: Float) -> Accessory.Part {
        let (lean, face): (Float, Float) = (17 * .pi / 180, 22 * .pi / 180)
        return Accessory.Part(from: SIMD2(side < 0 ? 0 : 0.5, 0), to: SIMD2(side < 0 ? 0.5 : 1, 1), columns: 6, rows: 6) { across, down in
            let (x, y) = ((across - 0.5) * earCm, (0.86 - down) * earCm)
            // 横に倒す
            let (lx, ly) = (x * cos(lean) + side * y * sin(lean), -side * x * sin(lean) + y * cos(lean))
            // 中ほどを奥へくぼませる
            let bowl = -0.10 * (earCm / 2 - abs(x))
            return SIMD3(side * 4.7 + lx * cos(face), 9.7 + ly, 0.6 - side * lx * sin(face) + bowl)
        }
    }

    /// めがねの前。左右へ行くほど奥へ回り込む。
    private static let front = Accessory.Part(from: SIMD2(0, 0), to: SIMD2(1, 0.5), columns: 12, rows: 4) { across, down in
        let x = (across - 0.5) * 16.4
        return SIMD3(x, 2.35 + (0.5 - down) * 8.2, 6.1 - 0.046 * x * x)
    }

    private static func temple(_ side: Float) -> Accessory.Part {
        @Sendable func back(_ across: Float) -> Float { side < 0 ? 1 - across : across }
        return Accessory.Part(
            from: SIMD2(side < 0 ? 1 : 0, 0.75), to: SIMD2(side < 0 ? 0 : 1, 1), columns: 6, rows: 1,
            shown: { 1 - smoothStep(0.25, 0.85, back($0)) }
        ) { across, down in
            let b = back(across)
            return SIMD3(side * (7.35 + 0.75 * b), 3.15 - 0.6 * b * b + (0.5 - down) * 1.6, 3.5 - 5.2 * b)
        }
    }

    /// 頭を囲む輪の前側。
    private static let crown = Accessory.Part(
        from: SIMD2(0, 0), to: SIMD2(1, 1), columns: 28, rows: 3, shown: { 1 - smoothStep(0.72, 0.96, abs($0 - 0.5) * 2) }
    ) { across, down in
        let a = (across - 0.5) * (168 * .pi / 180)
        let tall = (0.5 - down) * 6.6
        return SIMD3(8.3 * sin(a), 9.9 + tall - 0.6 * (1 - cos(a)), -2.6 + (9.3 - 0.12 * tall) * cos(a))
    }
}
