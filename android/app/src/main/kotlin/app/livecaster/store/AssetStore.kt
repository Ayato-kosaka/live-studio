package app.livecaster.store

import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.SceneCollection
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.util.UUID

/** 場面に貼る画像と、通知の音の置き場。端末の写真を写して持つ（元が消えても配信の画面が欠けないように）。 */
class AssetStore(
    context: Context,
    private val directory: File,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    private val resolver = context.applicationContext.contentResolver

    /** 場面の `assetId` から中身を引く。 */
    fun file(assetId: String): File? =
        File(directory, assetId).takeIf { assetId.none { c -> c == '/' || c == '\\' } && !assetId.startsWith(".") && it.isFile }

    /** 画像を取り込み、名前を返す。向きを直し、配信の画面より大きいものは縮める。読めなければ null。 */
    suspend fun importImage(uri: Uri): String? = importImage(ImageDecoder.createSource(resolver, uri))

    suspend fun importImage(file: File): String? = importImage(ImageDecoder.createSource(file))

    private suspend fun importImage(source: ImageDecoder.Source): String? = withContext(io) {
        try {
            val bitmap = ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                val longest = maxOf(info.size.width, info.size.height)
                if (longest > MAX_SIDE) {
                    decoder.setTargetSize(
                        (info.size.width * MAX_SIDE / longest).coerceAtLeast(1),
                        (info.size.height * MAX_SIDE / longest).coerceAtLeast(1),
                    )
                }
            }
            write(if (bitmap.hasAlpha()) "png" else "jpg") { out ->
                bitmap.compress(if (bitmap.hasAlpha()) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG, 92, out)
            }
        } catch (_: IOException) {
            null
        } catch (_: SecurityException) {
            null
        }
    }

    /** 通知の音を写す。大きすぎる・読めなければ null。 */
    suspend fun importSound(uri: Uri): String? = withContext(io) {
        try {
            val body = resolver.openInputStream(uri)?.use { it.readNBytesCompat(MAX_SOUND_BYTES + 1) } ?: return@withContext null
            if (body.isEmpty() || body.size > MAX_SOUND_BYTES) null else write("audio") { it.write(body) }
        } catch (_: IOException) {
            null
        } catch (_: SecurityException) {
            null
        }
    }

    /** どの場面からも使われていないものを消す。編集の途中に消さないよう、起動のときだけ呼ぶ。 */
    suspend fun removeUnused(scenes: SceneCollection) = withContext(io) {
        val used = scenes.scenes.flatMap { it.layers }.flatMapTo(mutableSetOf()) { layer ->
            when (layer) {
                is Layer.Image -> listOf(layer.assetId)
                is Layer.Alert -> listOfNotNull(layer.imageAssetId, layer.soundAssetId)
                else -> emptyList()
            }
        }
        directory.listFiles()?.filter { it.name !in used }?.forEach { it.delete() }
    }

    private fun write(extension: String, body: (java.io.OutputStream) -> Unit): String {
        directory.mkdirs()
        val name = "${UUID.randomUUID()}.$extension"
        val temporary = File(directory, "$name.tmp")
        temporary.outputStream().use(body)
        if (!temporary.renameTo(File(directory, name))) throw IOException("置けない")
        return name
    }

    private fun java.io.InputStream.readNBytesCompat(limit: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(16 * 1024)
        while (out.size() < limit) {
            val count = read(buffer, 0, minOf(buffer.size, limit - out.size()))
            if (count < 0) break
            out.write(buffer, 0, count)
        }
        return out.toByteArray()
    }

    private companion object {
        const val MAX_SIDE = 1920
        const val MAX_SOUND_BYTES = 5 * 1024 * 1024
    }
}
