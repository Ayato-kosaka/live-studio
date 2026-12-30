package app.livecaster.media.overlay

import android.graphics.BitmapFactory
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException

/** 動く画像（GIF・WebP。F-25）。終わりまで行ったら、頭に戻って続く。 */
interface FrameSequence {
    val width: Int
    val height: Int
    val frameCount: Int

    /** 次のコマを [canvas]（上の行から。`0xAARRGGBB`）に重ね、そのコマを出しておく長さ（ミリ秒）を返す。 */
    fun next(canvas: IntArray): Int

    companion object {
        /** 読み込む大きさの上限。 */
        const val MAX_BYTES = 10L * 1024 * 1024

        /** これより大きい絵は、1コマごとの復号と転送が重いので動かさない。 */
        const val MAX_SIDE = 1_024

        /** 動かない絵・大きすぎる絵・壊れた絵なら null。 */
        fun open(file: File): FrameSequence? {
            if (file.length() !in 1..MAX_BYTES) return null
            return try {
                val data = file.readBytes()
                val opened = when {
                    GifSequence.matches(data) -> GifSequence(data)
                    WebpSequence.matches(data) -> WebpSequence(data)
                    else -> null
                }
                opened?.takeIf { it.frameCount > 1 && it.width in 1..MAX_SIDE && it.height in 1..MAX_SIDE }
            } catch (_: IOException) {
                null
            } catch (_: IndexOutOfBoundsException) {
                // 途中で切れたファイル。
                null
            }
        }

        /** 0 や 10 ミリ秒と書いてある絵が多いが、どの表示ソフトも 100 ミリ秒として流している。 */
        internal fun delayOf(ms: Int): Int = if (ms <= 10) 100 else ms
    }
}

/** GIF89a。公開された仕様から書いたもの。 */
internal class GifSequence(private val data: ByteArray) : FrameSequence {
    private class Image(
        val at: Int,
        val delayMs: Int,
        /** 描いたあと、次のコマの前にどう片づけるか。 */
        val disposal: Int,
        val transparent: Int?,
    )

    override val width = u16(6)
    override val height = u16(8)
    private val globalPalette: IntArray?
    private val images = ArrayList<Image>()
    private var index = 0
    private var before: IntArray? = null
    private var last: IntArray? = null
    private var pixels = ByteArray(0)

    override val frameCount get() = images.size

    init {
        val flags = u8(10)
        var at = 13
        globalPalette = if (flags and 0x80 != 0) palette(at, flags).also { at += it.size * 3 } else null
        index(at)
        if (images.isEmpty()) throw IOException("コマの無い GIF")
    }

    private fun u8(at: Int) = data[at].toInt() and 0xff

    private fun u16(at: Int) = u8(at) or (u8(at + 1) shl 8)

    private fun palette(at: Int, flags: Int) = IntArray(2 shl (flags and 7)) { i ->
        OPAQUE or (u8(at + i * 3) shl 16) or (u8(at + i * 3 + 1) shl 8) or u8(at + i * 3 + 2)
    }

    /** コマの位置だけを先に拾う。中身は、出すときに1つずつ読む。 */
    private fun index(start: Int) {
        var at = start
        var delay = 0
        var disposal = 0
        var transparent: Int? = null
        // 最後まで書かれていないファイルは、読めた所までを流す。
        while (at < data.size) {
            when (u8(at)) {
                0x21 -> {
                    if (at + 6 < data.size && u8(at + 1) == 0xF9) {
                        val flags = u8(at + 3)
                        disposal = (flags shr 2) and 7
                        delay = u16(at + 4) * 10
                        transparent = if (flags and 1 != 0) u8(at + 6) else null
                    }
                    at = skipBlocks(at + 2)
                }
                0x2C -> {
                    if (at + 10 >= data.size) return
                    val flags = u8(at + 9)
                    val body = at + 10 + if (flags and 0x80 != 0) (2 shl (flags and 7)) * 3 else 0
                    val end = skipBlocks(body + 1)
                    if (end > data.size) return
                    images += Image(at, FrameSequence.delayOf(delay), disposal, transparent)
                    at = end
                    delay = 0
                    disposal = 0
                    transparent = null
                }
                else -> return
            }
        }
    }

    private fun skipBlocks(start: Int): Int {
        var at = start
        while (at < data.size) {
            val size = u8(at)
            at += size + 1
            if (size == 0) return at
        }
        return data.size + 1
    }

    override fun next(canvas: IntArray): Int {
        val image = images[index]
        if (index == 0) canvas.fill(0) else dispose(images[index - 1], canvas)
        if (image.disposal == RESTORE_PREVIOUS) before = canvas.copyOf()
        draw(image, canvas)
        index = (index + 1) % images.size
        return image.delayMs
    }

    private fun dispose(previous: Image, canvas: IntArray) {
        when (previous.disposal) {
            RESTORE_BACKGROUND -> {
                val left = u16(previous.at + 1)
                val top = u16(previous.at + 3)
                val right = minOf(width, left + u16(previous.at + 5))
                for (y in top until minOf(height, top + u16(previous.at + 7))) {
                    if (left < right) canvas.fill(0, y * width + left, y * width + right)
                }
            }
            RESTORE_PREVIOUS -> before?.copyInto(canvas)
        }
    }

    private fun draw(image: Image, canvas: IntArray) {
        val left = u16(image.at + 1)
        val top = u16(image.at + 3)
        val w = u16(image.at + 5)
        val h = u16(image.at + 7)
        val flags = u8(image.at + 9)
        var body = image.at + 10
        val colors = if (flags and 0x80 != 0) palette(body, flags).also { body += it.size * 3 } else globalPalette ?: return
        val count = w * h
        if (count <= 0 || count > FrameSequence.MAX_SIDE * FrameSequence.MAX_SIDE) return
        if (pixels.size < count) pixels = ByteArray(count)
        val read = decompress(body, count)
        val interlaced = flags and 0x40 != 0
        for (row in 0 until h) {
            val y = top + if (interlaced) interlacedRow(row, h) else row
            if (y >= height) continue
            for (x in 0 until minOf(w, width - left)) {
                val i = row * w + x
                if (i >= read) return
                val color = pixels[i].toInt() and 0xff
                if (color != image.transparent && color < colors.size) canvas[y * width + left + x] = colors[color]
            }
        }
    }

    /** 粗い行から4回に分けて送る並び。[row] 番目に届く行が、上から何行目か。 */
    private fun interlacedRow(row: Int, height: Int): Int {
        var left = row
        for ((start, step) in INTERLACE) {
            val rows = (height - start + step - 1) / step
            if (left < rows) return start + left * step
            left -= rows
        }
        return height
    }

    private val prefix = ShortArray(4_096)
    private val suffix = ByteArray(4_096)
    private val stack = ByteArray(4_097)

    /** LZW を戻して [pixels] に入れる。@return 読めた画素の数。 */
    private fun decompress(start: Int, count: Int): Int {
        val minimum = u8(start)
        if (minimum !in 1..8) return 0
        val clear = 1 shl minimum
        val end = clear + 1
        for (i in 0 until clear) suffix[i] = i.toByte()
        var size = minimum + 1
        var available = clear + 2
        var old = -1
        var first = 0
        var bits = 0
        var held = 0
        var out = 0
        var at = start + 1
        var blockLeft = 0
        while (out < count) {
            while (held < size) {
                if (blockLeft == 0) {
                    blockLeft = u8(at++)
                    if (blockLeft == 0) return out
                }
                bits = bits or (u8(at++) shl held)
                held += 8
                blockLeft--
            }
            var code = bits and ((1 shl size) - 1)
            bits = bits ushr size
            held -= size
            if (code == clear) {
                size = minimum + 1
                available = clear + 2
                old = -1
                continue
            }
            if (code == end || code > available) return out
            if (old == -1) {
                if (code >= clear) return out
                pixels[out++] = suffix[code]
                old = code
                first = code
                continue
            }
            val incoming = code
            var depth = 0
            if (code == available) {
                stack[depth++] = first.toByte()
                code = old
            }
            while (code >= clear) {
                stack[depth++] = suffix[code]
                code = prefix[code].toInt() and 0xffff
            }
            first = suffix[code].toInt() and 0xff
            stack[depth++] = first.toByte()
            if (available < 4_096) {
                prefix[available] = old.toShort()
                suffix[available] = first.toByte()
                available++
                if (available == 1 shl size && size < 12) size++
            }
            old = incoming
            while (depth > 0 && out < count) pixels[out++] = stack[--depth]
        }
        return out
    }

    companion object {
        private const val OPAQUE = 0xFF shl 24
        private const val RESTORE_BACKGROUND = 2
        private const val RESTORE_PREVIOUS = 3
        private val INTERLACE = listOf(0 to 8, 4 to 8, 2 to 4, 1 to 2)

        fun matches(data: ByteArray) = data.size > 13 && String(data, 0, 4, Charsets.ISO_8859_1) == "GIF8"
    }
}

/**
 * 動く WebP。入れ物だけを読み、1コマずつを動かない WebP に包み直して、OS の復号に渡す。
 */
internal class WebpSequence(private val data: ByteArray) : FrameSequence {
    private class Image(
        val x: Int,
        val y: Int,
        val width: Int,
        val height: Int,
        val delayMs: Int,
        val blend: Boolean,
        val clearAfter: Boolean,
        /** 中の塊（透明度と絵）の範囲。 */
        val from: Int,
        val to: Int,
    )

    override var width = 0
        private set
    override var height = 0
        private set
    private val images = ArrayList<Image>()
    private var index = 0

    override val frameCount get() = images.size

    init {
        chunks(12, data.size) { name, from, to ->
            when (name) {
                "VP8X" -> {
                    width = u24(from + 4) + 1
                    height = u24(from + 7) + 1
                }
                "ANMF" -> {
                    val flags = u8(from + 15)
                    images += Image(
                        x = u24(from) * 2,
                        y = u24(from + 3) * 2,
                        width = u24(from + 6) + 1,
                        height = u24(from + 9) + 1,
                        delayMs = FrameSequence.delayOf(u24(from + 12)),
                        blend = flags and 2 == 0,
                        clearAfter = flags and 1 != 0,
                        from = from + 16,
                        to = to,
                    )
                }
            }
        }
        if (images.any { it.x + it.width > width || it.y + it.height > height }) throw IOException("コマが絵の外にある")
    }

    private fun u8(at: Int) = data[at].toInt() and 0xff

    private fun u24(at: Int) = u8(at) or (u8(at + 1) shl 8) or (u8(at + 2) shl 16)

    private inline fun chunks(start: Int, end: Int, each: (name: String, from: Int, to: Int) -> Unit) {
        var at = start
        while (at + 8 <= end) {
            val size = u24(at + 4) or (u8(at + 7) shl 24)
            val to = at + 8 + size
            if (size < 0 || to > end) return
            each(String(data, at, 4, Charsets.ISO_8859_1), at + 8, to)
            at = to + (size and 1)
        }
    }

    override fun next(canvas: IntArray): Int {
        val image = images[index]
        if (index == 0) {
            canvas.fill(0)
        } else {
            images[index - 1].takeIf { it.clearAfter }?.let { p ->
                for (y in p.y until p.y + p.height) canvas.fill(0, y * width + p.x, y * width + p.x + p.width)
            }
        }
        draw(image, canvas)
        index = (index + 1) % images.size
        return image.delayMs
    }

    private fun draw(image: Image, canvas: IntArray) {
        val single = wrap(image)
        // 復号できないコマは、前のコマのまま進める。
        val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(single, 0, single.size, size)
        // 入れ物と中の絵で大きさの違うファイルは壊れている。そのまま復号すると、メモリを使い切ることがある。
        if (size.outWidth != image.width || size.outHeight != image.height) return
        val bitmap = BitmapFactory.decodeByteArray(single, 0, single.size) ?: return
        val row = IntArray(image.width * image.height)
        bitmap.getPixels(row, 0, image.width, 0, 0, image.width, image.height)
        for (y in 0 until image.height) for (x in 0 until image.width) {
            val at = (image.y + y) * width + image.x + x
            val color = row[y * image.width + x]
            canvas[at] = if (image.blend) over(color, canvas[at]) else color
        }
        bitmap.recycle()
    }

    /** 透明度を掛けていない色どうしの重ね。 */
    private fun over(top: Int, bottom: Int): Int {
        val a = top ushr 24
        if (a == 255 || bottom ushr 24 == 0) return top
        if (a == 0) return bottom
        val under = (bottom ushr 24) * (255 - a) / 255
        val alpha = a + under
        fun mix(shift: Int) = (((top ushr shift) and 0xff) * a + ((bottom ushr shift) and 0xff) * under) / alpha
        return (alpha shl 24) or (mix(16) shl 16) or (mix(8) shl 8) or mix(0)
    }

    private fun wrap(image: Image): ByteArray {
        var hasAlpha = false
        chunks(image.from, image.to) { name, _, _ -> if (name == "ALPH") hasAlpha = true }
        val out = ByteArrayOutputStream(image.to - image.from + 30)
        fun name(value: String) = out.write(value.toByteArray(Charsets.ISO_8859_1))
        fun number(value: Int, bytes: Int) = repeat(bytes) { out.write(value ushr (it * 8)) }
        val body = image.to - image.from
        name("RIFF")
        number(4 + body + if (hasAlpha) 18 else 0, 4)
        name("WEBP")
        if (hasAlpha) {
            name("VP8X")
            number(10, 4)
            number(0x10, 4)
            number(image.width - 1, 3)
            number(image.height - 1, 3)
        }
        out.write(data, image.from, body)
        return out.toByteArray()
    }

    companion object {
        fun matches(data: ByteArray): Boolean =
            data.size > 30 && String(data, 0, 4, Charsets.ISO_8859_1) == "RIFF" && String(data, 8, 4, Charsets.ISO_8859_1) == "WEBP"
    }
}
