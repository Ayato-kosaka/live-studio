package app.livecaster.media.overlay

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.util.Log
import app.livecaster.core.qr.QrCode
import app.livecaster.core.scene.TextStyle
import app.livecaster.media.AssetResolver
import app.livecaster.media.gl.ContentRect
import java.io.IOException
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** 出来た絵。[content] は枠の中のどこに置くか。画像は枠の形で変わるので null にし、描くときに計算する。 */
internal class PaintedArtwork(val bitmap: Bitmap, val content: ContentRect?)

/**
 * 文字と画像を絵に起こす。GL を止めないよう、別のスレッドで動かす。
 * 文字は、枠いっぱいではなく字のある範囲だけの絵にする（透明な広い面を毎コマ重ねると、それだけで熱になる）。
 */
internal class ArtworkPainter(private val assets: AssetResolver, private val shortSide: Int) {
    fun paint(artwork: Artwork): PaintedArtwork? = when (artwork) {
        is Artwork.Image -> loadImage(artwork.assetId)?.let { PaintedArtwork(it, content = null) }
        is Artwork.Text -> paintText(artwork)
        is Artwork.Qr -> paintQr(artwork)
        is Artwork.Comments -> paintComments(artwork)
        is Artwork.Drawing -> paintDrawing(artwork)
        is Artwork.Emoji -> paintEmoji(artwork)
    }

    /** 升の大きさを画素の整数倍にする。端数があると、縁がぼけて読み取りにくくなる。 */
    private fun paintQr(art: Artwork.Qr): PaintedArtwork {
        val code = QrCode.of(art.content)
        val cells = code.size + QrCode.QUIET * 2
        val cell = (art.side / cells).coerceAtLeast(1)
        val bitmap = Bitmap.createBitmap(cells * cell, cells * cell, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.drawColor(Color.parseColor(art.backgroundColor))
        val paint = Paint().apply { color = Color.parseColor(art.color) }
        for (y in 0 until code.size) for (x in 0 until code.size) {
            if (!code[x, y]) continue
            val left = ((x + QrCode.QUIET) * cell).toFloat()
            val top = ((y + QrCode.QUIET) * cell).toFloat()
            canvas.drawRect(left, top, left + cell, top + cell, paint)
        }
        return PaintedArtwork(bitmap, content = null)
    }

    /** 描いた所だけの絵にする。点をそのままつなぐと角ばるので、点と点の真ん中を通る曲線でつなぐ。 */
    private fun paintDrawing(art: Artwork.Drawing): PaintedArtwork? {
        val area = RectF()
        val lines = art.strokes.filter { it.points.size >= 2 }.map { stroke ->
            val thickness = (stroke.width * shortSide).coerceAtLeast(1f)
            val path = Path()
            val points = stroke.points
            fun x(i: Int) = points[i * 2] * art.width
            fun y(i: Int) = points[i * 2 + 1] * art.height
            path.moveTo(x(0), y(0))
            val count = points.size / 2
            for (i in 1 until count - 1) path.quadTo(x(i), y(i), (x(i) + x(i + 1)) / 2, (y(i) + y(i + 1)) / 2)
            // 1点だけなら、同じ所への線にして丸い点を打つ。
            path.lineTo(x(count - 1), y(count - 1))
            for (i in 0 until count) {
                val dot = RectF(x(i) - thickness, y(i) - thickness, x(i) + thickness, y(i) + thickness)
                if (area.isEmpty) area.set(dot) else area.union(dot)
            }
            Triple(path, thickness, stroke.color)
        }
        if (lines.isEmpty() || !area.intersect(0f, 0f, art.width.toFloat(), art.height.toFloat())) return null
        val left = floor(area.left)
        val top = floor(area.top)
        val width = ceil(area.right - left).toInt().coerceIn(1, art.width)
        val height = ceil(area.bottom - top).toInt().coerceIn(1, art.height)
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.translate(-left, -top)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND
            strokeJoin = Paint.Join.ROUND
        }
        for ((path, thickness, color) in lines) {
            paint.strokeWidth = thickness
            paint.color = Color.parseColor(color)
            canvas.drawPath(path, paint)
        }
        return PaintedArtwork(
            bitmap,
            ContentRect(left / art.width, top / art.height, width.toFloat() / art.width, height.toFloat() / art.height),
        )
    }

    private fun paintEmoji(art: Artwork.Emoji): PaintedArtwork {
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { textSize = EMOJI_SIDE * 0.8f }
        val layout = StaticLayout.Builder.obtain(art.text, 0, art.text.length, paint, EMOJI_SIDE)
            .setAlignment(Layout.Alignment.ALIGN_CENTER)
            .setIncludePad(false)
            .build()
        val bitmap = Bitmap.createBitmap(EMOJI_SIDE, EMOJI_SIDE, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.translate(0f, (EMOJI_SIDE - layout.height) / 2f)
        layout.draw(canvas)
        return PaintedArtwork(bitmap, content = null)
    }

    private class Bubble(val layouts: List<StaticLayout>, val width: Float, val height: Float)

    /** 新しいものから順に下から積み、入らなくなったらやめる。 */
    private fun paintComments(art: Artwork.Comments): PaintedArtwork? {
        val style = art.style
        val textSize = style.size * shortSide
        val outline = style.outlineColor?.let { textSize * 0.12f } ?: 0f
        val padding = ceil(outline / 2 + if (style.backgroundColor != null) textSize * 0.35f else 1f)
        val gap = textSize * 0.25f
        val innerWidth = (art.width - 2 * padding).toInt()
        if (innerWidth <= 0) return null
        val bubbles = ArrayDeque<Bubble>()
        var room = art.height.toFloat()
        for (item in art.items.asReversed()) {
            var left = room - 2 * padding
            val layouts = ArrayList<StaticLayout>()
            // 長い1件で、ほかの人の分まで埋めない。
            val rows = mutableListOf<Pair<String, Boolean>>()
            item.heading?.takeIf { it.isNotBlank() }?.let { rows += it to true }
            item.body.takeIf { it.isNotBlank() }?.let { rows += it to false }
            var cut = false
            for ((text, isName) in rows) {
                val size = if (isName) textSize * HEADING_RATIO else textSize
                val made = layout(text, style, size, innerWidth, left, bold = isName || style.bold, maxLines = if (isName) 1 else 3)
                if (made == null) {
                    cut = true
                    break
                }
                layouts += made
                left -= made.height
            }
            if (cut || layouts.isEmpty()) break
            val bubble = Bubble(
                layouts,
                width = min(art.width.toFloat(), layouts.maxOf { it.widest() } + 2 * padding),
                height = layouts.sumOf { it.height } + 2 * padding,
            )
            bubbles.addFirst(bubble)
            room -= bubble.height + gap
            if (room <= 0) break
        }
        if (bubbles.isEmpty()) return null

        val alignment = alignmentOf(style)
        val width = ceil(bubbles.maxOf { it.width }).toInt().coerceIn(1, art.width)
        val height = ceil(bubbles.sumOf { it.height.toDouble() } + gap * (bubbles.size - 1)).toInt().coerceIn(1, art.height)
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        val background = style.backgroundColor?.let { Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor(it) } }
        var y = 0f
        for (bubble in bubbles) {
            val x = (width - bubble.width) * alignment
            val radius = textSize * 0.25f
            if (background != null) canvas.drawRoundRect(x, y, x + bubble.width, y + bubble.height, radius, radius, background)
            var line = y + padding
            for (layout in bubble.layouts) {
                canvas.save()
                canvas.translate(x + padding - (innerWidth - (bubble.width - 2 * padding)) * alignment, line)
                drawOutlined(layout, canvas, style, outline)
                canvas.restore()
                line += layout.height
            }
            y += bubble.height + gap
        }
        val w = width.toFloat() / art.width
        val h = height.toFloat() / art.height
        // いつも枠の下の端に付ける。件数が減っても、新しいコメントの場所が動かないように。
        return PaintedArtwork(bitmap, ContentRect((1 - w) * alignment, 1 - h, w, h))
    }

    private fun alignmentOf(style: TextStyle) = when (style.align) {
        TextStyle.Align.LEFT -> 0f
        TextStyle.Align.CENTER -> 0.5f
        TextStyle.Align.RIGHT -> 1f
    }

    private fun loadImage(assetId: String): Bitmap? {
        val file = assets.resolve(assetId) ?: return null
        return try {
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(file)) { decoder, info, _ ->
                // GPU へ送るので、CPU から読める形で受け取る。
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val longer = max(info.size.width, info.size.height)
                if (longer > MAX_IMAGE_SIDE) {
                    val ratio = MAX_IMAGE_SIDE.toFloat() / longer
                    decoder.setTargetSize(
                        (info.size.width * ratio).roundToInt().coerceAtLeast(1),
                        (info.size.height * ratio).roundToInt().coerceAtLeast(1),
                    )
                }
            }
        } catch (e: IOException) {
            Log.w("ArtworkPainter", "画像を読めない", e)
            null
        }
    }

    private fun paintText(art: Artwork.Text): PaintedArtwork? {
        val image = art.imageAssetId?.let(::loadImage)
        val texts = listOfNotNull(art.lines.heading, art.lines.body).any { it.isNotBlank() }
        if (!texts && image == null) return null
        // 枠に入らない大きさを選ばれても、消さずに、入る大きさまで小さくする。段を決めておくのは、もっと大きくしても同じ大きさに落ち着くように。
        val wanted = art.style.size * shortSide
        return paintText(art, image, wanted) ?: generateSequence(shortSide * 0.2f) { it * 0.95f }
            .takeWhile { it >= MIN_TEXT_SIZE }
            .filter { it < wanted }
            .firstNotNullOfOrNull { paintText(art, image, it) }
    }

    /** 見出しも本文も、1行ずつは入らなければ null。 */
    private fun paintText(art: Artwork.Text, image: Bitmap?, textSize: Float): PaintedArtwork? {
        val style = art.style
        val outline = style.outlineColor?.let { textSize * 0.12f } ?: 0f
        // 縁取りと下地のぶん、字を内側に寄せる。
        val padding = ceil(outline / 2 + if (style.backgroundColor != null) textSize * 0.35f else 1f)
        val maxWidth = if (art.singleLine) MAX_FLOWING_WIDTH else art.width
        val innerWidth = (maxWidth - 2 * padding).toInt()
        val innerHeight = art.height - 2 * padding
        if (innerWidth <= 0 || innerHeight <= 0) return null

        val imageHeight = if (image == null) {
            0f
        } else {
            // 画像は上半分まで。残りを字に使う。
            min(innerHeight * 0.5f, innerWidth.toFloat() * image.height / image.width)
        }
        val gap = textSize * 0.2f
        var room = innerHeight - if (image != null) imageHeight + gap else 0f

        val layouts = ArrayList<StaticLayout>()
        art.lines.heading?.takeIf { it.isNotBlank() }?.let { heading ->
            val laid = layout(heading, style, textSize * HEADING_RATIO, innerWidth, room, bold = true) ?: return null
            layouts += laid
            room -= laid.height
        }
        if (art.lines.body.isNotBlank()) {
            val lines = if (art.singleLine) 1 else MAX_LINES
            layouts += layout(art.lines.body, style, textSize, innerWidth, room, style.bold, lines) ?: return null
        }

        val textHeight = layouts.sumOf { it.height }.toFloat()
        val contentHeight = textHeight + if (image != null) imageHeight + if (layouts.isEmpty()) 0f else gap else 0f
        val textWidth = layouts.maxOfOrNull { it.widest() } ?: 0f
        val imageWidth = image?.let { imageHeight * it.width / it.height } ?: 0f
        val contentWidth = min(innerWidth.toFloat(), max(textWidth, imageWidth))
        val width = ceil(contentWidth + 2 * padding).toInt().coerceIn(1, maxWidth)
        val height = ceil(contentHeight + 2 * padding).toInt().coerceIn(1, art.height)

        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        style.backgroundColor?.let {
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor(it) }
            val radius = textSize * 0.25f
            canvas.drawRoundRect(0f, 0f, width.toFloat(), height.toFloat(), radius, radius, paint)
        }
        val alignment = alignmentOf(style)
        var y = padding
        if (image != null) {
            val x = padding + (width - 2 * padding - imageWidth) * alignment
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
            canvas.drawBitmap(image, null, RectF(x, y, x + imageWidth, y + imageHeight), paint)
            y += imageHeight + gap
        }
        for (layout in layouts) {
            // 行の幅は枠いっぱいで組んであるので、切り詰めた絵の中に寄せ直す。
            canvas.save()
            canvas.translate(padding - (innerWidth - (width - 2 * padding)) * alignment, y)
            drawOutlined(layout, canvas, style, outline)
            canvas.restore()
            y += layout.height
        }
        val w = width.toFloat() / art.width
        val h = height.toFloat() / art.height
        return PaintedArtwork(bitmap, ContentRect((1 - w) * alignment, (1 - h) / 2, w, h))
    }

    /** [maxHeight] に入る行数で切り、入らない分は「…」にする。1行も入らなければ null。 */
    private fun layout(
        text: String,
        style: TextStyle,
        size: Float,
        width: Int,
        maxHeight: Float,
        bold: Boolean,
        maxLines: Int = MAX_LINES,
    ): StaticLayout? {
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = size
            typeface = if (bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
            color = Color.parseColor(style.color)
        }
        val alignment = when (style.align) {
            TextStyle.Align.LEFT -> Layout.Alignment.ALIGN_NORMAL
            TextStyle.Align.CENTER -> Layout.Alignment.ALIGN_CENTER
            TextStyle.Align.RIGHT -> Layout.Alignment.ALIGN_OPPOSITE
        }
        fun build(lines: Int) = StaticLayout.Builder.obtain(text, 0, text.length, paint, width)
            .setAlignment(alignment)
            .setIncludePad(false)
            .setMaxLines(lines)
            .setEllipsize(TextUtils.TruncateAt.END)
            .build()

        val full = build(maxLines)
        if (full.height <= maxHeight) return full
        val fitting = (0 until full.lineCount).count { full.getLineBottom(it) <= maxHeight }
        return if (fitting == 0) null else build(fitting)
    }

    private fun drawOutlined(layout: StaticLayout, canvas: Canvas, style: TextStyle, outline: Float) {
        val paint = layout.paint
        style.outlineColor?.let {
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = outline
            paint.strokeJoin = Paint.Join.ROUND
            paint.color = Color.parseColor(it)
            layout.draw(canvas)
        }
        paint.style = Paint.Style.FILL
        paint.color = Color.parseColor(style.color)
        layout.draw(canvas)
    }

    private fun StaticLayout.widest(): Float = (0 until lineCount).maxOf { getLineWidth(it) }

    private companion object {
        const val MAX_IMAGE_SIDE = 1_920
        const val MAX_LINES = 40

        /** 流す文字の1行の長さ。これより長い分は「…」にする。GPU が受け取れる大きさの範囲。 */
        const val MAX_FLOWING_WIDTH = 4_096
        const val EMOJI_SIDE = 256

        /** 1080 の画面での画素。これより小さい字は読めない。 */
        const val MIN_TEXT_SIZE = 10f
        const val HEADING_RATIO = 0.8f
    }
}
