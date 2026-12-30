package app.livecaster.media.overlay

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.util.Log
import app.livecaster.core.scene.TextStyle
import app.livecaster.media.AssetResolver
import app.livecaster.media.gl.ContentRect
import java.io.IOException
import kotlin.math.ceil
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
        val style = art.style
        val textSize = style.size * shortSide
        val outline = style.outlineColor?.let { textSize * 0.12f } ?: 0f
        // 縁取りと下地のぶん、字を内側に寄せる。
        val padding = ceil(outline / 2 + if (style.backgroundColor != null) textSize * 0.35f else 1f)
        val innerWidth = (art.width - 2 * padding).toInt()
        val innerHeight = art.height - 2 * padding
        if (innerWidth <= 0 || innerHeight <= 0) return null

        val image = art.imageAssetId?.let(::loadImage)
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
            layout(heading, style, textSize * HEADING_RATIO, innerWidth, room, bold = true)?.let {
                layouts += it
                room -= it.height
            }
        }
        if (art.lines.body.isNotBlank()) {
            layout(art.lines.body, style, textSize, innerWidth, room, style.bold)?.let { layouts += it }
        }
        if (layouts.isEmpty() && image == null) return null

        val textHeight = layouts.sumOf { it.height }.toFloat()
        val contentHeight = textHeight + if (image != null) imageHeight + if (layouts.isEmpty()) 0f else gap else 0f
        val textWidth = layouts.maxOfOrNull { it.widest() } ?: 0f
        val imageWidth = image?.let { imageHeight * it.width / it.height } ?: 0f
        val contentWidth = min(innerWidth.toFloat(), max(textWidth, imageWidth))
        val width = ceil(contentWidth + 2 * padding).toInt().coerceIn(1, art.width)
        val height = ceil(contentHeight + 2 * padding).toInt().coerceIn(1, art.height)

        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        style.backgroundColor?.let {
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor(it) }
            val radius = textSize * 0.25f
            canvas.drawRoundRect(0f, 0f, width.toFloat(), height.toFloat(), radius, radius, paint)
        }
        val alignment = when (style.align) {
            TextStyle.Align.LEFT -> 0f
            TextStyle.Align.CENTER -> 0.5f
            TextStyle.Align.RIGHT -> 1f
        }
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

        val full = build(MAX_LINES)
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
        const val HEADING_RATIO = 0.8f
    }
}
