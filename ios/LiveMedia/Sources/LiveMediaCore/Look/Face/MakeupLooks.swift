/// メイクの組み合わせ1つ。色は sRGB の 0xRRGGBB で、明るい所で見たときの色。実際には、写っている肌の明るさに合わせる。
/// 濃さは 0〜1。
struct MakeupLook: Sendable {
    let id: String
    let label: String
    let lip: Int
    let lipAmount: Float
    /// 内側ほど濃くする割合。0 なら一様。
    let lipBlur: Float
    /// 唇のつや。
    let lipShine: Float
    let cheek: Int
    let cheekAmount: Float
    let brow: Int
    let browAmount: Float
    let shadow: Int
    let shadowAmount: Float
    /// 目のきわを締める色。
    let deep: Int
    let deepAmount: Float
    /// まぶたのきらめき。
    let shimmer: Float
    let liner: Int
    let linerAmount: Float
    /// 涙袋。
    let tearBag: Float
}

/// 弱い順。`id` は保存した設定に残るので変えない。Android の `MakeupLooks` と同じ値（`testdata/face/looks.json` で確かめる）。
enum MakeupLooks {
    static let all = [
        MakeupLook(
            id: "bare", label: "素顔ひとはけ", lip: 0xC97B72, lipAmount: 0.40, lipBlur: 0.3, lipShine: 0.15,
            cheek: 0xF0A398, cheekAmount: 0.30, brow: 0x5B4636, browAmount: 0.22, shadow: 0xC79C84, shadowAmount: 0.22,
            deep: 0x8C6250, deepAmount: 0.18, shimmer: 0.0, liner: 0x3A2A24, linerAmount: 0.25, tearBag: 0.15
        ),
        MakeupLook(
            id: "dew", label: "朝つゆ", lip: 0xD9706C, lipAmount: 0.52, lipBlur: 0.45, lipShine: 0.60,
            cheek: 0xF6A093, cheekAmount: 0.34, brow: 0x65503F, browAmount: 0.26, shadow: 0xDDA991, shadowAmount: 0.34,
            deep: 0x97695A, deepAmount: 0.22, shimmer: 0.45, liner: 0x3F2C26, linerAmount: 0.38, tearBag: 0.40
        ),
        MakeupLook(
            id: "sakura", label: "桜かさね", lip: 0xDB5F78, lipAmount: 0.62, lipBlur: 0.60, lipShine: 0.35,
            cheek: 0xF58FA2, cheekAmount: 0.40, brow: 0x6A5242, browAmount: 0.30, shadow: 0xE6A0A4, shadowAmount: 0.42,
            deep: 0xA4606A, deepAmount: 0.26, shimmer: 0.35, liner: 0x452A2B, linerAmount: 0.50, tearBag: 0.60
        ),
        MakeupLook(
            id: "coral", label: "珊瑚のひかり", lip: 0xE2583F, lipAmount: 0.68, lipBlur: 0.30, lipShine: 0.45,
            cheek: 0xF98A66, cheekAmount: 0.42, brow: 0x6B4A34, browAmount: 0.34, shadow: 0xE79B6C, shadowAmount: 0.45,
            deep: 0xA85B3C, deepAmount: 0.30, shimmer: 0.50, liner: 0x40261C, linerAmount: 0.55, tearBag: 0.45
        ),
        MakeupLook(
            id: "chestnut", label: "栗ひめ", lip: 0xA9483C, lipAmount: 0.76, lipBlur: 0.15, lipShine: 0.10,
            cheek: 0xDE8568, cheekAmount: 0.38, brow: 0x4F3627, browAmount: 0.44, shadow: 0xB07A58, shadowAmount: 0.52,
            deep: 0x6B3F2A, deepAmount: 0.40, shimmer: 0.15, liner: 0x2A1812, linerAmount: 0.72, tearBag: 0.40
        ),
        MakeupLook(
            id: "rose", label: "薔薇いろの午後", lip: 0xB83252, lipAmount: 0.82, lipBlur: 0.20, lipShine: 0.25,
            cheek: 0xE97590, cheekAmount: 0.38, brow: 0x523A35, browAmount: 0.42, shadow: 0xC07386, shadowAmount: 0.50,
            deep: 0x743347, deepAmount: 0.36, shimmer: 0.40, liner: 0x2B141B, linerAmount: 0.78, tearBag: 0.50
        ),
        MakeupLook(
            id: "crimson", label: "夜会の紅", lip: 0xB3121F, lipAmount: 0.92, lipBlur: 0.0, lipShine: 0.30,
            cheek: 0xDB6A5C, cheekAmount: 0.38, brow: 0x3B2820, browAmount: 0.55, shadow: 0xB98A5E, shadowAmount: 0.56,
            deep: 0x4A2A20, deepAmount: 0.50, shimmer: 0.70, liner: 0x140B0A, linerAmount: 0.95, tearBag: 0.30
        ),
        MakeupLook(
            id: "stage", label: "舞台ばえ", lip: 0xC2184B, lipAmount: 0.96, lipBlur: 0.0, lipShine: 0.55,
            cheek: 0xF2607D, cheekAmount: 0.48, brow: 0x33221C, browAmount: 0.66, shadow: 0xA2567E, shadowAmount: 0.70,
            deep: 0x3E1B34, deepAmount: 0.62, shimmer: 0.85, liner: 0x0E0709, linerAmount: 1.0, tearBag: 0.75
        ),
    ]

    static func find(_ id: String?) -> MakeupLook? { all.first { $0.id == id } }
}

/// 0xRRGGBB → 0〜1 の3つ。
func rgb(_ hex: Int) -> SIMD3<Float> { SIMD3(Float(hex >> 16 & 0xFF), Float(hex >> 8 & 0xFF), Float(hex & 0xFF)) / 255 }
