package app.livecaster.core.qr

import kotlin.math.abs

/**
 * QR コード（F-24）。JIS X 0510（ISO/IEC 18004）の決まりから書いたもの。
 *
 * 中身はいつも UTF-8 のまま入れる。URL にも日本語にも1つの書き方で済み、[MAX_BYTES] までなら画面の上で読める細かさに収まる。
 * 配信の映像は圧縮で荒れるので、誤りの訂正は入る限り強くする（少なくとも M: 約15%）。
 */
class QrCode private constructor(val size: Int, private val dark: BooleanArray) {
    /** 左上を (0, 0) とする升目が黒か。まわりの余白は含まない（描く側で [QUIET] 升とる）。 */
    operator fun get(x: Int, y: Int): Boolean = dark[y * size + x]

    /** 誤りの訂正の強さ。[formatBits] は形式の情報に書く印。 */
    private enum class Level(val formatBits: Int) { M(0), Q(3), H(2) }

    companion object {
        const val MAX_BYTES = 500

        /** 読み取りに要る、まわりの余白の升の数。 */
        const val QUIET = 4

        /** @throws IllegalArgumentException 空、または UTF-8 で [MAX_BYTES] を超える。 */
        fun of(text: String): QrCode {
            val bytes = text.encodeToByteArray()
            require(bytes.isNotEmpty()) { "空の QR は作れない" }
            require(bytes.size <= MAX_BYTES) { "QR に入れる字が長すぎる" }
            val version = (1..EC_PER_BLOCK.getValue(Level.M).size).first { bytes.size <= capacity(it, Level.M) }
            // 大きさを変えずに、入る範囲でいちばん強い訂正にする。
            val level = Level.entries.last { bytes.size <= capacity(version, it) }
            val codewords = interleave(dataCodewords(bytes, version, level), version, level)
            val plain = Matrix(version).apply { placeData(codewords) }
            val best = (0..7).map { mask -> plain.masked(mask, level) }.minBy { it.penalty() }
            return QrCode(best.size, best.dark)
        }

        private fun capacity(version: Int, level: Level): Int {
            val bits = dataBytes(version, level) * 8 - 4 - countBits(version)
            return bits / 8
        }

        private fun countBits(version: Int) = if (version <= 9) 8 else 16

        private fun dataCodewords(bytes: ByteArray, version: Int, level: Level): ByteArray {
            val total = dataBytes(version, level)
            val bits = BitWriter(total)
            bits.write(0b0100, 4)
            bits.write(bytes.size, countBits(version))
            for (b in bytes) bits.write(b.toInt() and 0xff, 8)
            // 終わりの印（最大4つの0）のあと、残りを決まった2つの値で埋める。
            bits.skip(minOf(4, total * 8 - bits.length))
            bits.alignToByte()
            var pad = 0xEC
            while (bits.length < total * 8) {
                bits.write(pad, 8)
                pad = pad xor 0xEC xor 0x11
            }
            return bits.data
        }

        /** データを塊に分け、塊ごとに訂正の符号を付けて、互い違いに並べる（汚れが1つの塊に集まらないように）。 */
        private fun interleave(data: ByteArray, version: Int, level: Level): ByteArray {
            val blocks = BLOCKS.getValue(level)[version - 1]
            val ecSize = EC_PER_BLOCK.getValue(level)[version - 1]
            val total = totalCodewords(version)
            val shortBlocks = blocks - total % blocks
            val shortData = total / blocks - ecSize
            val divisor = ReedSolomon.generator(ecSize)
            val dataBlocks = ArrayList<ByteArray>()
            var at = 0
            for (i in 0 until blocks) {
                val size = shortData + if (i < shortBlocks) 0 else 1
                dataBlocks += data.copyOfRange(at, at + size)
                at += size
            }
            val ecBlocks = dataBlocks.map { ReedSolomon.remainder(it, divisor) }
            val out = ArrayList<Byte>(total)
            for (i in 0..shortData) for (block in dataBlocks) if (i < block.size) out += block[i]
            for (i in 0 until ecSize) for (block in ecBlocks) out += block[i]
            return out.toByteArray()
        }

        private fun dataBytes(version: Int, level: Level) =
            totalCodewords(version) - EC_PER_BLOCK.getValue(level)[version - 1] * BLOCKS.getValue(level)[version - 1]

        /** 位置の印などを除いて、データに使える升から数える。 */
        private fun totalCodewords(version: Int): Int {
            var modules = (16 * version + 128) * version + 64
            if (version >= 2) {
                val align = version / 7 + 2
                modules -= (25 * align - 10) * align - 55
                if (version >= 7) modules -= 36
            }
            return modules / 8
        }

        // 規格の表。[MAX_BYTES] が M で入る版 17 まで。
        private val EC_PER_BLOCK = mapOf(
            Level.M to intArrayOf(10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28),
            Level.Q to intArrayOf(13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28),
            Level.H to intArrayOf(17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28),
        )
        private val BLOCKS = mapOf(
            Level.M to intArrayOf(1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11),
            Level.Q to intArrayOf(1, 1, 2, 2, 4, 4, 6, 6, 8, 8, 8, 10, 12, 16, 12, 17, 16),
            Level.H to intArrayOf(1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18, 16, 19),
        )
    }

    private class BitWriter(bytes: Int) {
        val data = ByteArray(bytes)
        var length = 0
            private set

        fun write(value: Int, bits: Int) {
            for (i in bits - 1 downTo 0) {
                if ((value ushr i) and 1 != 0) data[length / 8] = (data[length / 8].toInt() or (0x80 ushr length % 8)).toByte()
                length++
            }
        }

        fun skip(bits: Int) {
            length += bits
        }

        fun alignToByte() {
            length = (length + 7) / 8 * 8
        }
    }

    /** 256個の数の体（x^8+x^4+x^3+x^2+1）の上の計算。 */
    private object ReedSolomon {
        private fun multiply(a: Int, b: Int): Int {
            var out = 0
            for (i in 7 downTo 0) {
                out = (out shl 1) xor ((out ushr 7) * 0x11D)
                out = out xor (((b ushr i) and 1) * a)
            }
            return out
        }

        /** (x-1)(x-2)(x-4)… を展開した係数。最高次の1は省く。 */
        fun generator(degree: Int): IntArray {
            val out = IntArray(degree)
            out[degree - 1] = 1
            var root = 1
            repeat(degree) {
                for (j in out.indices) {
                    out[j] = multiply(out[j], root)
                    if (j + 1 < degree) out[j] = out[j] xor out[j + 1]
                }
                root = multiply(root, 2)
            }
            return out
        }

        fun remainder(data: ByteArray, divisor: IntArray): ByteArray {
            val out = IntArray(divisor.size)
            for (b in data) {
                val factor = (b.toInt() and 0xff) xor out[0]
                out.copyInto(out, 0, 1)
                out[out.lastIndex] = 0
                for (i in out.indices) out[i] = out[i] xor multiply(divisor[i], factor)
            }
            return ByteArray(out.size) { out[it].toByte() }
        }
    }

    private class Matrix(private val version: Int, val dark: BooleanArray, private val fixed: BooleanArray) {
        val size = version * 4 + 17

        constructor(version: Int) : this(
            version,
            BooleanArray((version * 4 + 17) * (version * 4 + 17)),
            BooleanArray((version * 4 + 17) * (version * 4 + 17)),
        ) {
            for (i in 0 until size) {
                fix(6, i, i % 2 == 0)
                fix(i, 6, i % 2 == 0)
            }
            finder(3, 3)
            finder(size - 4, 3)
            finder(3, size - 4)
            val centers = alignmentCenters()
            for (y in centers) for (x in centers) {
                // 3つの隅は、大きい印と重なる。
                val nearFinder = (x == 6 && y == 6) || (x == 6 && y == size - 7) || (x == size - 7 && y == 6)
                if (!nearFinder) square(x, y, 2) { it != 1 }
            }
            writeFormat(0)
            writeVersion()
        }

        private fun fix(x: Int, y: Int, value: Boolean) {
            dark[y * size + x] = value
            fixed[y * size + x] = true
        }

        /** 中心からの近さ（0〜[radius]）で塗り分ける四角。 */
        private inline fun square(cx: Int, cy: Int, radius: Int, isDark: (Int) -> Boolean) {
            for (dy in -radius..radius) for (dx in -radius..radius) {
                val x = cx + dx
                val y = cy + dy
                if (x in 0 until size && y in 0 until size) fix(x, y, isDark(maxOf(abs(dx), abs(dy))))
            }
        }

        private fun finder(cx: Int, cy: Int) = square(cx, cy, 4) { it != 2 && it != 4 }

        private fun alignmentCenters(): List<Int> {
            if (version == 1) return emptyList()
            val count = version / 7 + 2
            val step = (version * 8 + count * 3 + 5) / (count * 4 - 4) * 2
            return (listOf(6) + List(count - 1) { size - 7 - it * step }.reversed())
        }

        private fun writeFormat(data: Int) {
            var rest = data
            repeat(10) { rest = (rest shl 1) xor ((rest ushr 9) * 0x537) }
            val bits = ((data shl 10) or rest) xor 0x5412
            fun bit(i: Int) = (bits ushr i) and 1 != 0
            for (i in 0..5) fix(8, i, bit(i))
            fix(8, 7, bit(6))
            fix(8, 8, bit(7))
            fix(7, 8, bit(8))
            for (i in 9..14) fix(14 - i, 8, bit(i))
            for (i in 0..7) fix(size - 1 - i, 8, bit(i))
            for (i in 8..14) fix(8, size - 15 + i, bit(i))
            fix(8, size - 8, true)
        }

        private fun writeVersion() {
            if (version < 7) return
            var rest = version
            repeat(12) { rest = (rest shl 1) xor ((rest ushr 11) * 0x1F25) }
            val bits = (version shl 12) or rest
            for (i in 0..17) {
                val value = (bits ushr i) and 1 != 0
                fix(size - 11 + i % 3, i / 3, value)
                fix(i / 3, size - 11 + i % 3, value)
            }
        }

        /** 右下から2列ずつ、上下に折り返しながら置く。 */
        fun placeData(codewords: ByteArray) {
            var i = 0
            var right = size - 1
            while (right >= 1) {
                if (right == 6) right = 5
                for (step in 0 until size) {
                    for (j in 0..1) {
                        val x = right - j
                        val upward = (right + 1) and 2 == 0
                        val y = if (upward) size - 1 - step else step
                        if (fixed[y * size + x] || i >= codewords.size * 8) continue
                        dark[y * size + x] = (codewords[i / 8].toInt() ushr (7 - i % 8)) and 1 != 0
                        i++
                    }
                }
                right -= 2
            }
        }

        fun masked(mask: Int, level: Level): Matrix {
            val out = Matrix(version, dark.copyOf(), fixed)
            for (y in 0 until size) for (x in 0 until size) {
                if (fixed[y * size + x]) continue
                val flip = when (mask) {
                    0 -> (x + y) % 2 == 0
                    1 -> y % 2 == 0
                    2 -> x % 3 == 0
                    3 -> (x + y) % 3 == 0
                    4 -> (x / 3 + y / 2) % 2 == 0
                    5 -> x * y % 2 + x * y % 3 == 0
                    6 -> (x * y % 2 + x * y % 3) % 2 == 0
                    else -> ((x + y) % 2 + x * y % 3) % 2 == 0
                }
                if (flip) out.dark[y * size + x] = !out.dark[y * size + x]
            }
            out.writeFormat((level.formatBits shl 3) or mask)
            return out
        }

        /** 読み取りにくい並びほど大きい（規格の4つの決まり）。 */
        fun penalty(): Int {
            var sum = 0
            for (vertical in listOf(false, true)) for (line in 0 until size) {
                fun at(i: Int) = if (vertical) dark[i * size + line] else dark[line * size + i]
                var run = 1
                for (i in 1..size) {
                    if (i < size && at(i) == at(i - 1)) {
                        run++
                    } else {
                        if (run >= 5) sum += run - 2
                        run = 1
                    }
                }
                // 位置の印と紛れる並び（黒1白1黒3白1黒1 の前か後ろに白4）。
                for (i in 0..size - 7) {
                    if (!FINDER_LIKE.indices.all { at(i + it) == FINDER_LIKE[it] }) continue
                    val before = (1..4).all { i - it < 0 || !at(i - it) }
                    val after = (7..10).all { i + it >= size || !at(i + it) }
                    if (before || after) sum += 40
                }
            }
            for (y in 0 until size - 1) for (x in 0 until size - 1) {
                val c = dark[y * size + x]
                if (c == dark[y * size + x + 1] && c == dark[(y + 1) * size + x] && c == dark[(y + 1) * size + x + 1]) sum += 3
            }
            val percent = dark.count { it } * 100 / dark.size
            return sum + abs(percent - 50) / 5 * 10
        }

        private companion object {
            val FINDER_LIKE = booleanArrayOf(true, false, true, true, true, false, true)
        }
    }
}
