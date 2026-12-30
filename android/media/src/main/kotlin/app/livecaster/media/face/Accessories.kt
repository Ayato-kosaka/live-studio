package app.livecaster.media.face

import java.io.DataInputStream
import java.nio.ByteBuffer
import java.util.zip.InflaterInputStream
import kotlin.math.cos
import kotlin.math.sin

/**
 * 顔に付ける飾り。絵は `tools/beauty/make_accessories.py` で描いた自作のもの。
 * 頭の立体の座標（標準の顔と同じ cm）に置いた面として持ち、頭の向きに合わせて描く。
 */
class Accessory internal constructor(
    /** 保存した設定に残るので変えない。 */
    val id: String,
    val label: String,
    internal val textureWidth: Int,
    internal val textureHeight: Int,
    internal val parts: List<Part>,
) {
    /**
     * 曲がった板1枚。[u0]〜[v1] は絵の中の範囲（左上が原点）。[at] は板の中の位置（0〜1、左上から）→ 頭の中の位置。
     */
    internal class Part(
        val u0: Float,
        val v0: Float,
        val u1: Float,
        val v1: Float,
        val columns: Int,
        val rows: Int,
        /** 板の左右の位置（0〜1）ごとの濃さ。髪の中へ入って見えなくなる端を、宙に浮かせず消す。 */
        val shown: (across: Float) -> Float = { 1f },
        val at: (across: Float, down: Float) -> FloatArray,
    )

    internal fun readTexture(): ByteBuffer {
        val bytes = ByteArray(textureWidth * textureHeight * 4)
        val stream = checkNotNull(Accessory::class.java.getResourceAsStream("/app/livecaster/media/face/accessory_$id.bin")) { "飾りの絵が無い: $id" }
        DataInputStream(InflaterInputStream(stream)).use { it.readFully(bytes) }
        return ByteBuffer.allocateDirect(bytes.size).put(bytes).also { it.flip() }
    }
}

object Accessories {
    val all: List<Accessory> = listOf(
        Accessory("cat", "ねこの耳", 1024, 512, listOf(-1f, 1f).map(::ear)),
        Accessory("glasses", "丸めがね", 1024, 512, listOf(front()) + listOf(-1f, 1f).map(::temple)),
        Accessory("flowers", "花かんむり", 1024, 256, listOf(crown())),
    )

    fun find(id: String?): Accessory? = all.firstOrNull { it.id == id }

    /** 耳1つ。外へ少し倒し、少し外を向ける。 */
    private fun ear(side: Float): Accessory.Part {
        val (from, to) = if (side < 0) 0f to 0.5f else 0.5f to 1f
        val lean = Math.toRadians(17.0).toFloat()
        val face = Math.toRadians(22.0).toFloat()
        return Accessory.Part(from, 0f, to, 1f, 6, 6) { across, down ->
            val x = (across - 0.5f) * EAR_CM
            val y = (0.86f - down) * EAR_CM
            // 横に倒す
            val lx = x * cos(lean) + side * y * sin(lean)
            val ly = -side * x * sin(lean) + y * cos(lean)
            // 中ほどを奥へくぼませる
            val bowl = -0.10f * (EAR_CM / 2 - kotlin.math.abs(x))
            floatArrayOf(side * 4.7f + lx * cos(face), 9.7f + ly, 0.6f - side * lx * sin(face) + bowl)
        }
    }

    /** めがねの前。左右へ行くほど奥へ回り込む。 */
    private fun front() = Accessory.Part(0f, 0f, 1f, 0.5f, 12, 4) { across, down ->
        val x = (across - 0.5f) * 16.4f
        val y = 2.35f + (0.5f - down) * 8.2f
        floatArrayOf(x, y, 6.1f - 0.046f * x * x)
    }

    private fun temple(side: Float): Accessory.Part = Accessory.Part(
        if (side < 0) 1f else 0f, 0.75f, if (side < 0) 0f else 1f, 1f, 6, 1,
        shown = { across -> 1f - smoothStep(0.25f, 0.85f, if (side < 0) 1 - across else across) },
    ) { across, down ->
        val back = if (side < 0) 1 - across else across
        floatArrayOf(side * (7.35f + 0.75f * back), 3.15f - 0.6f * back * back + (0.5f - down) * 1.6f, 3.5f - 5.2f * back)
    }

    /** 頭を囲む輪の前側。 */
    private fun crown() = Accessory.Part(
        0f, 0f, 1f, 1f, 28, 3,
        shown = { across -> 1f - smoothStep(0.72f, 0.96f, kotlin.math.abs(across - 0.5f) * 2) },
    ) { across, down ->
        val a = (across - 0.5f) * Math.toRadians(168.0).toFloat()
        val tall = (0.5f - down) * 6.6f
        floatArrayOf(8.3f * sin(a), 9.9f + tall - 0.6f * (1 - cos(a)), -2.6f + (9.3f - 0.12f * tall) * cos(a))
    }

    private const val EAR_CM = 8.4f
}
