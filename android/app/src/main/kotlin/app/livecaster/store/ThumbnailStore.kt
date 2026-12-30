package app.livecaster.store

import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.graphics.Rect
import android.net.Uri
import app.livecaster.core.youtube.ThumbnailImage
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** 次の配信に付けるサムネイルを1枚だけ持つ。YouTube のおすすめ（1280×720・16:9）に切りそろえ、送れる大きさにしておく。 */
class ThumbnailStore(context: Context, private val directory: File, private val io: CoroutineDispatcher = Dispatchers.IO) {
    private val resolver = context.applicationContext.contentResolver

    fun file(name: String?): File? = name?.let { File(directory, it) }?.takeIf(File::isFile)

    /** 取り込んで、新しい名前を返す。前の1枚は消す。読めない・置けないなら null で、前の1枚は残る。 */
    suspend fun import(uri: Uri): String? = withContext(io) {
        try {
            val bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(resolver, uri)) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val scale = maxOf(WIDTH.toFloat() / info.size.width, HEIGHT.toFloat() / info.size.height)
                val width = (info.size.width * scale).roundToInt().coerceAtLeast(WIDTH)
                val height = (info.size.height * scale).roundToInt().coerceAtLeast(HEIGHT)
                decoder.setTargetSize(width, height)
                val left = (width - WIDTH) / 2
                val top = (height - HEIGHT) / 2
                decoder.crop = Rect(left, top, left + WIDTH, top + HEIGHT)
            }
            val bytes = compress(bitmap)
            directory.mkdirs()
            val name = "${UUID.randomUUID()}.jpg"
            val temporary = File(directory, "$name.tmp")
            temporary.writeBytes(bytes)
            if (!temporary.renameTo(File(directory, name))) throw IOException("置けない")
            directory.listFiles()?.filter { it.name != name }?.forEach(File::delete)
            name
        } catch (_: IOException) {
            null
        } catch (_: SecurityException) {
            null
        }
    }

    suspend fun clear() {
        withContext(io) { directory.listFiles()?.forEach(File::delete) }
    }

    private fun compress(bitmap: Bitmap): ByteArray {
        for (quality in listOf(90, 75, 50)) {
            val out = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
            if (out.size() <= ThumbnailImage.MAX_BYTES) return out.toByteArray()
        }
        throw IOException("大きすぎる")
    }

    private companion object {
        const val WIDTH = 1280
        const val HEIGHT = 720
    }
}
