package app.livecaster.media.encode

import org.junit.Test
import kotlin.random.Random
import kotlin.test.assertContentEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertSame

class AnnexBTest {
    private fun b(vararg v: Int) = ByteArray(v.size) { v[it].toByte() }

    private val sps = b(0x67, 0x64, 0, 0x28, 0xAC)
    private val pps = b(0x68, 0xEE, 0x3C, 0x80)
    private val idr = b(0x65, 0x88, 0x84, 0, 0x33)
    private val start4 = b(0, 0, 0, 1)
    private val start3 = b(0, 0, 1)

    @Test
    fun 別々でも1つにまとまっていてもSPSとPPSを取り出す() {
        for (sets in listOf(
            AnnexB.parameterSets(start4 + sps, start4 + pps),
            AnnexB.parameterSets(start4 + sps + start4 + pps, null),
            AnnexB.parameterSets(start3 + b(0x09, 0xF0) + start3 + sps + start3 + pps),
        )) {
            assertContentEquals(sps, assertNotNull(sets).sps)
            assertContentEquals(pps, sets.pps)
        }
        assertNull(AnnexB.parameterSets(start4 + sps))
    }

    @Test
    fun 初めから約束の形なら複製しない() {
        val frame = start4 + idr
        assertSame(frame, AnnexB.normalize(frame))
    }

    @Test
    fun キーフレームの前に付いたSPSとPPSを外し開始符号をそろえる() {
        val slice2 = b(0x65, 0x01, 0x80)
        val frame = start4 + sps + start4 + pps + start3 + idr + start3 + slice2
        assertContentEquals(start4 + idr + start4 + slice2, AnnexB.normalize(frame))
    }

    @Test
    fun 画の中身が無ければ渡さない() {
        assertNull(AnnexB.normalize(start4 + sps + start4 + pps))
        assertNull(AnnexB.normalize(ByteArray(0)))
        assertNull(AnnexB.normalize(b(1, 2, 3)))
    }

    @Test
    fun どんな中身でも1バイトも失わない() {
        val random = Random(5)
        repeat(300) {
            // 規格どおり、中に開始符号と紛れる並びを含まず、0 で終わらない NAL。
            val nals = List(random.nextInt(1, 5)) {
                b(0x41) + ByteArray(random.nextInt(1, 200)) { i -> if (i % 3 == 2) random.nextInt(4, 256).toByte() else random.nextInt(0, 3).toByte() } + b(0x80)
            }
            val frame = nals.fold(ByteArray(0)) { all, nal -> all + (if (random.nextBoolean()) start4 else start3) + nal }
            val expected = nals.fold(ByteArray(0)) { all, nal -> all + start4 + nal }
            assertContentEquals(expected, AnnexB.normalize(frame))
        }
    }
}
