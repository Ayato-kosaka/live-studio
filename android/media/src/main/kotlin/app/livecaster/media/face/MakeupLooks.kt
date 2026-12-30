package app.livecaster.media.face

/**
 * メイクの組み合わせ1つ。色は sRGB の 0xRRGGBB で、明るい所で見たときの色。実際には、写っている肌の明るさに合わせる。
 * 濃さは 0〜1。
 */
class MakeupLook internal constructor(
    val id: String,
    val label: String,
    internal val lip: Int,
    internal val lipAmount: Float,
    /** 内側ほど濃くする割合。0 なら一様。 */
    internal val lipBlur: Float,
    /** 唇のつや。 */
    internal val lipShine: Float,
    internal val cheek: Int,
    internal val cheekAmount: Float,
    internal val brow: Int,
    internal val browAmount: Float,
    internal val shadow: Int,
    internal val shadowAmount: Float,
    /** 目のきわを締める色。 */
    internal val deep: Int,
    internal val deepAmount: Float,
    /** まぶたのきらめき。 */
    internal val shimmer: Float,
    internal val liner: Int,
    internal val linerAmount: Float,
    /** 涙袋。 */
    internal val tearBag: Float,
)

/** 弱い順。[MakeupLook.id] は保存した設定に残るので変えない。 */
object MakeupLooks {
    val all: List<MakeupLook> = listOf(
        MakeupLook(
            "bare", "素顔ひとはけ", 0xC97B72, 0.40f, 0.3f, 0.15f, 0xF0A398, 0.30f, 0x5B4636, 0.22f,
            0xC79C84, 0.22f, 0x8C6250, 0.18f, 0.0f, 0x3A2A24, 0.25f, 0.15f,
        ),
        MakeupLook(
            "dew", "朝つゆ", 0xD9706C, 0.52f, 0.45f, 0.60f, 0xF6A093, 0.42f, 0x65503F, 0.26f,
            0xDDA991, 0.36f, 0x97695A, 0.28f, 0.45f, 0x3F2C26, 0.38f, 0.40f,
        ),
        MakeupLook(
            "sakura", "桜かさね", 0xDB5F78, 0.62f, 0.60f, 0.35f, 0xF58FA2, 0.58f, 0x6A5242, 0.30f,
            0xE6A0A4, 0.52f, 0xA4606A, 0.40f, 0.35f, 0x452A2B, 0.50f, 0.60f,
        ),
        MakeupLook(
            "coral", "珊瑚のひかり", 0xE2583F, 0.68f, 0.30f, 0.45f, 0xF98A66, 0.60f, 0x6B4A34, 0.34f,
            0xE79B6C, 0.55f, 0xA85B3C, 0.44f, 0.50f, 0x40261C, 0.55f, 0.45f,
        ),
        MakeupLook(
            "chestnut", "栗ひめ", 0xA9483C, 0.76f, 0.15f, 0.10f, 0xDE8568, 0.50f, 0x4F3627, 0.44f,
            0xB07A58, 0.68f, 0x6B3F2A, 0.62f, 0.15f, 0x2A1812, 0.72f, 0.40f,
        ),
        MakeupLook(
            "rose", "薔薇いろの午後", 0xB83252, 0.82f, 0.20f, 0.25f, 0xE97590, 0.52f, 0x523A35, 0.42f,
            0xC07386, 0.70f, 0x743347, 0.62f, 0.40f, 0x2B141B, 0.78f, 0.50f,
        ),
        MakeupLook(
            "crimson", "夜会の紅", 0xB3121F, 0.92f, 0.0f, 0.30f, 0xDB6A5C, 0.48f, 0x3B2820, 0.55f,
            0xB98A5E, 0.66f, 0x4A2A20, 0.76f, 0.70f, 0x140B0A, 0.95f, 0.30f,
        ),
        MakeupLook(
            "stage", "舞台ばえ", 0xC2184B, 0.96f, 0.0f, 0.55f, 0xF2607D, 0.60f, 0x33221C, 0.66f,
            0xA2567E, 0.85f, 0x3E1B34, 0.90f, 0.85f, 0x0E0709, 1.0f, 0.75f,
        ),
    )

    fun find(id: String?): MakeupLook? = all.firstOrNull { it.id == id }
}
