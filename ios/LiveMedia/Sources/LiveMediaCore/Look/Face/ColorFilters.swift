import Foundation

/// 色のフィルター。式を自分で決めて、立体の表（3D LUT）に焼いてから使う。式がどれだけ込み入っても、描く費用は1回引くだけ。
public struct ColorFilter: Sendable {
    public static let size = 33

    /// 保存した設定に残るので変えない。
    public let id: String
    let label: String
    private let grade: @Sendable (inout Grade) -> Void

    fileprivate init(_ id: String, _ label: String, _ grade: @escaping @Sendable (inout Grade) -> Void) {
        (self.id, self.label, self.grade) = (id, label, grade)
    }

    /// 0〜1 の色1つに掛けた結果。
    func apply(_ c: SIMD3<Float>) -> SIMD3<Float> {
        var g = Grade(c: c)
        grade(&g)
        return g.c
    }

    /// 赤がいちばん速く変わる並びの RGBA。
    public func cube() -> [UInt8] {
        let last = Float(Self.size - 1)
        let steps = 0..<Self.size
        return steps.flatMap { b in
            steps.flatMap { g in
                steps.flatMap { r in
                    let c = apply(SIMD3(Float(r), Float(g), Float(b)) / last) * 255 + 0.5
                    return [UInt8(c.x), UInt8(c.y), UInt8(c.z), 255]
                }
            }
        }
    }
}

/// 色の作りかたの部品。呼んだ順に掛かる。
private struct Grade {
    var c: SIMD3<Float>

    private mutating func each(_ f: (Float) -> Float) { for i in 0..<3 { c[i] = f(c[i]).held(0, 1) } }

    /// 黒の底と白の天井。
    mutating func levels(floor: Float, ceiling: Float) { each { floor + $0 * (ceiling - floor) } }

    /// 中間の明るさ。1 より大きいと明るい。
    mutating func mid(_ gamma: Float) { each { pow($0, 1 / gamma) } }

    /// S 字。暗部と明部をなだらかに保ったまま、中間の差を広げる。
    mutating func contrast(_ k: Float) { each { $0 + k * ($0 * $0 * (3 - 2 * $0) - $0) } }

    mutating func saturation(_ k: Float) {
        let y = luma(c)
        each { y + ($0 - y) * k }
    }

    mutating func gain(_ red: Float, _ green: Float, _ blue: Float) {
        c *= SIMD3(red, green, blue)
        each { $0 }
    }

    /// 暗い所と明るい所に、別の色をのせる。
    mutating func split(shadow: Int, light: Int, amount: Float) {
        let y = luma(c)
        let dark = (rgb(shadow) - 0.5) * ((1 - y) * (1 - y) * 4 * min(y, 0.5))
        let bright = (rgb(light) - 0.5) * (y * y * 4 * min(1 - y, 0.5))
        c += amount * (dark + bright)
        each { $0 }
    }
}

/// Android の `ColorFilters` と同じ式（`testdata/face/looks.json` で確かめる）。
public enum ColorFilters {
    static let all = [
        ColorFilter("suhada", "素肌びより") {
            $0.mid(1.12); $0.gain(1.02, 1.0, 0.985); $0.saturation(0.96); $0.contrast(0.10)
        },
        ColorFilter("asatsuyu", "朝つゆ") {
            $0.mid(1.18); $0.gain(0.985, 1.0, 1.03); $0.saturation(0.92); $0.levels(floor: 0.03, ceiling: 1)
        },
        ColorFilter("komorebi", "木もれ日") {
            $0.contrast(0.18); $0.gain(1.05, 1.02, 0.92); $0.split(shadow: 0x5A7A60, light: 0xFFE2A8, amount: 0.22); $0.mid(1.06)
        },
        ColorFilter("sango", "珊瑚") {
            $0.mid(1.10); $0.gain(1.03, 0.985, 0.99); $0.split(shadow: 0x8A5C88, light: 0xFFB8AC, amount: 0.42); $0.saturation(1.06)
        },
        ColorFilter("yuubae", "夕ばえ") {
            $0.gain(1.08, 0.99, 0.88); $0.split(shadow: 0x503C78, light: 0xFFB070, amount: 0.36); $0.contrast(0.22); $0.saturation(1.10)
        },
        ColorFilter("usugumori", "薄ぐもり") {
            $0.saturation(0.72); $0.split(shadow: 0x6C7C90, light: 0xD6DEE8, amount: 0.20); $0.levels(floor: 0.05, ceiling: 0.97); $0.mid(1.08)
        },
        ColorFilter("minamo", "水面") {
            $0.gain(0.95, 1.01, 1.05); $0.split(shadow: 0x287090, light: 0xE8F4F0, amount: 0.28); $0.contrast(0.20); $0.saturation(1.05)
        },
        ColorFilter("film", "古い写真") {
            $0.contrast(0.30); $0.saturation(0.74); $0.split(shadow: 0x3C6A78, light: 0xFFD890, amount: 0.44); $0.levels(floor: 0.09, ceiling: 0.93)
        },
        ColorFilter("yozora", "夜空の街") {
            $0.contrast(0.34); $0.split(shadow: 0x30509A, light: 0xFFC890, amount: 0.40); $0.saturation(1.14); $0.mid(1.04)
        },
        ColorFilter("sumi", "墨") {
            $0.saturation(0); $0.contrast(0.32); $0.gain(1.01, 1.0, 0.975); $0.levels(floor: 0.02, ceiling: 1)
        },
    ]

    public static func find(_ id: String?) -> ColorFilter? { all.first { $0.id == id } }
}
