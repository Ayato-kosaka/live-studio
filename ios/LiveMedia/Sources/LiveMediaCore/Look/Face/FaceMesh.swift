import Foundation
import LiveCore

/// 顔の点の網。`tools/beauty/make_face_assets.py` が作ったファイルを読む。Android も同じファイルを使う。
/// 点の番号は MediaPipe の顔の点と同じ（0〜467。468〜477 は瞳で、網には入らない）。
public struct FaceMesh: Sendable {
    public static let points = 478
    public static let meshPoints = 468
    /// 塗る場所の面（RGBA）の1辺と枚数。
    public static let regionSize = 512
    public static let regionMaps = 4

    /// 標準の顔の立体の位置（cm。x は絵の右、y は上、z は手前）。
    let shape: [SIMD3<Float>]
    /// 塗る場所の面での座標。左上が (0, 0)。ひろげた点のぶんが後ろに続く。
    public let uv: [SIMD2<Float>]
    /// 額の上へひろげた点の、もとの点と、ひろげる割合。番号は `meshPoints` から。
    let top: [(of: Int, reach: Float)]
    /// 顔の表の三角形。目と口の内側を含まない。
    public let skin: [UInt16]
    /// 左右の目の内側。
    public let eyes: [UInt16]
    /// 口の内側。
    public let mouth: [UInt16]

    /// `mesh.bin` の中身。小さい側が先に並ぶ数（リトルエンディアン）。
    public init(_ data: Data) throws {
        var bytes = data[...]
        func take<T: FixedWidthInteger>(_ count: Int, _ type: T.Type) throws -> [T] {
            let size = MemoryLayout<T>.size
            guard count >= 0, bytes.count >= count * size else { throw ContractError("顔の網が途中で切れている") }
            defer { bytes = bytes.dropFirst(count * size) }
            return (0..<count).map { i in
                (0..<size).reduce(0) { $0 | T(truncatingIfNeeded: bytes[bytes.startIndex + i * size + $1]) << T($1 * 8) }
            }
        }
        func floats(_ count: Int) throws -> [Float] { try take(count, UInt32.self).map(Float.init(bitPattern:)) }
        func places(_ count: Int) throws -> [SIMD2<Float>] {
            let v = try floats(count * 2)
            return (0..<count).map { SIMD2(v[$0 * 2], v[$0 * 2 + 1]) }
        }
        let head = try take(5, UInt32.self).map(Int.init)
        guard head[0] == Self.meshPoints, head.allSatisfy({ $0 < 10_000 }) else { throw ContractError("顔の網の形が違う") }
        let v = try floats(head[0] * 3)
        shape = (0..<head[0]).map { SIMD3(v[$0 * 3], v[$0 * 3 + 1], v[$0 * 3 + 2]) }
        let uv = try places(head[0])
        let topOf = try take(head[1], UInt16.self)
        let reach = try floats(head[1])
        self.uv = try uv + places(head[1])
        top = zip(topOf, reach).map { (Int($0), $1) }
        skin = try take(head[2] * 3, UInt16.self)
        eyes = try take(head[3] * 3, UInt16.self)
        mouth = try take(head[4] * 3, UInt16.self)
        guard (skin + eyes + mouth).allSatisfy({ $0 < self.uv.count }), top.allSatisfy({ $0.of < Self.meshPoints }) else {
            throw ContractError("顔の網の番号が範囲の外")
        }
    }
}

/// 顔の点の番号。「右」は写っている人の右（鏡でない絵では左側）。
enum FacePoint {
    static let chin = 152
    static let rightEyeOuter = 33
    static let leftEyeOuter = 263
    static let noseTip = 4
    static let rightMouth = 61
    static let leftMouth = 291

    static let oval = [
        10, 338, 297, 332, 284, 251, 389, 356, 454, 323, 361, 288, 397, 365, 379, 378, 400, 377,
        152, 148, 176, 149, 150, 136, 172, 58, 132, 93, 234, 127, 162, 21, 54, 103, 67, 109,
    ]
    static let rightEye = [33, 7, 163, 144, 145, 153, 154, 155, 133, 173, 157, 158, 159, 160, 161, 246]
    static let leftEye = [263, 249, 390, 373, 374, 380, 381, 382, 362, 398, 384, 385, 386, 387, 388, 466]
    static let rightBrow = [70, 105, 107, 46, 52, 55]
    static let leftBrow = [300, 334, 336, 276, 282, 285]
    static let lips = [61, 40, 37, 0, 267, 270, 291, 321, 314, 17, 84, 91]
    static let innerLip = [78, 191, 80, 81, 82, 13, 312, 311, 310, 415, 308, 324, 318, 402, 317, 14, 87, 178, 88, 95]
    static let wings = [129, 64, 98, 358, 294, 327]
    static let bridge = [193, 122, 196, 236, 417, 351, 419, 456]
    static let midLine = [168, 6, 195, 4]
    static let underEyes = [230, 232, 121, 450, 452, 350]

    /// 口とあごが動いても動かない点。頭の向きは、これだけで決める。
    static let rigid = [
        10, 109, 338, 67, 297, 54, 284, 127, 356, 234, 454, 151, 9, 8, 168, 6, 197, 195, 5, 4, 1,
        33, 133, 263, 362, 130, 359, 129, 358, 98, 327, 122, 351, 116, 345, 34, 264,
    ]
}

/// `from` で 0、`to` で 1。`from` が大きければ逆向き。
func smoothStep(_ from: Float, _ to: Float, _ x: Float) -> Float {
    let t = ((x - from) / (to - from)).held(0, 1)
    return t * t * (3 - 2 * t)
}

extension Float {
    func held(_ low: Float, _ high: Float) -> Float { Swift.min(Swift.max(self, low), high) }
}

/// 明るさ。
func luma(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }

func length(_ v: SIMD2<Float>) -> Float { (v * v).sum().squareRoot() }

func length(_ v: SIMD3<Float>) -> Float { (v * v).sum().squareRoot() }

func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

extension SIMD3 {
    var xy: SIMD2<Scalar> { SIMD2(x, y) }
}
