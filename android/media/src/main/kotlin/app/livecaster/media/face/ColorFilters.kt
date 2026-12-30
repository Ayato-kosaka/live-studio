package app.livecaster.media.face

import java.nio.ByteBuffer
import kotlin.math.pow

/**
 * 色のフィルター。式を自分で決めて、立体の表（3D LUT）に焼いてから使う。式がどれだけ込み入っても、描く費用は1回引くだけ。
 */
class ColorFilter internal constructor(
    /** 保存した設定に残るので変えない。 */
    val id: String,
    val label: String,
    private val grade: Grade.() -> Unit,
) {
    /** 0〜1 の色1つに掛けた結果。 */
    fun apply(r: Float, g: Float, b: Float): FloatArray = Grade(r, g, b).apply(grade).result()

    /** 赤がいちばん速く変わる並びの RGBA。 */
    internal fun cube(size: Int = SIZE): ByteBuffer {
        val out = ByteBuffer.allocateDirect(size * size * size * 4)
        val last = (size - 1).toFloat()
        for (b in 0 until size) for (g in 0 until size) for (r in 0 until size) {
            for (v in apply(r / last, g / last, b / last)) out.put((v * 255f + 0.5f).toInt().toByte())
            out.put(-1)
        }
        out.flip()
        return out
    }

    companion object {
        const val SIZE = 33
    }
}

/** 色の作りかたの部品。呼んだ順に掛かる。 */
internal class Grade(private var r: Float, private var g: Float, private var b: Float) {
    private fun luma() = 0.2126f * r + 0.7152f * g + 0.0722f * b

    private inline fun each(f: (Float) -> Float) {
        r = f(r).coerceIn(0f, 1f)
        g = f(g).coerceIn(0f, 1f)
        b = f(b).coerceIn(0f, 1f)
    }

    /** 黒の底と白の天井。 */
    fun levels(floor: Float, ceiling: Float) = each { floor + it * (ceiling - floor) }

    /** 中間の明るさ。1 より大きいと明るい。 */
    fun mid(gamma: Float) = each { it.pow(1f / gamma) }

    /** S 字。暗部と明部をなだらかに保ったまま、中間の差を広げる。 */
    fun contrast(k: Float) = each { it + k * (it * it * (3 - 2 * it) - it) }

    fun saturation(k: Float) {
        val y = luma()
        each { y + (it - y) * k }
    }

    fun gain(red: Float, green: Float, blue: Float) {
        r = (r * red).coerceIn(0f, 1f)
        g = (g * green).coerceIn(0f, 1f)
        b = (b * blue).coerceIn(0f, 1f)
    }

    /** 暗い所と明るい所に、別の色をのせる。 */
    fun split(shadow: Int, light: Int, amount: Float) {
        val y = luma()
        fun mix(v: Float, shift: Int): Float {
            val dark = ((shadow shr shift) and 0xff) / 255f - 0.5f
            val bright = ((light shr shift) and 0xff) / 255f - 0.5f
            return (v + amount * (dark * (1 - y) * (1 - y) * 4 * y.coerceAtMost(0.5f) + bright * y * y * 4 * (1 - y).coerceAtMost(0.5f)))
                .coerceIn(0f, 1f)
        }
        r = mix(r, 16)
        g = mix(g, 8)
        b = mix(b, 0)
    }

    fun result() = floatArrayOf(r, g, b)
}

object ColorFilters {
    val all: List<ColorFilter> = listOf(
        ColorFilter("suhada", "素肌びより") {
            mid(1.12f); gain(1.02f, 1.0f, 0.985f); saturation(0.96f); contrast(0.10f)
        },
        ColorFilter("asatsuyu", "朝つゆ") {
            mid(1.18f); gain(0.985f, 1.0f, 1.03f); saturation(0.92f); levels(0.03f, 1f)
        },
        ColorFilter("komorebi", "木もれ日") {
            contrast(0.18f); gain(1.05f, 1.02f, 0.92f); split(0x5A7A60, 0xFFE2A8, 0.22f); mid(1.06f)
        },
        ColorFilter("sango", "珊瑚") {
            mid(1.10f); gain(1.03f, 0.985f, 0.99f); split(0x8A5C88, 0xFFB8AC, 0.42f); saturation(1.06f)
        },
        ColorFilter("yuubae", "夕ばえ") {
            gain(1.08f, 0.99f, 0.88f); split(0x503C78, 0xFFB070, 0.36f); contrast(0.22f); saturation(1.10f)
        },
        ColorFilter("usugumori", "薄ぐもり") {
            saturation(0.72f); split(0x6C7C90, 0xD6DEE8, 0.20f); levels(0.05f, 0.97f); mid(1.08f)
        },
        ColorFilter("minamo", "水面") {
            gain(0.95f, 1.01f, 1.05f); split(0x287090, 0xE8F4F0, 0.28f); contrast(0.20f); saturation(1.05f)
        },
        ColorFilter("film", "古い写真") {
            contrast(0.30f); saturation(0.74f); split(0x3C6A78, 0xFFD890, 0.44f); levels(0.09f, 0.93f)
        },
        ColorFilter("yozora", "夜空の街") {
            contrast(0.34f); split(0x30509A, 0xFFC890, 0.40f); saturation(1.14f); mid(1.04f)
        },
        ColorFilter("sumi", "墨") {
            saturation(0f); contrast(0.32f); gain(1.01f, 1.0f, 0.975f); levels(0.02f, 1f)
        },
    )

    fun find(id: String?): ColorFilter? = all.firstOrNull { it.id == id }
}
