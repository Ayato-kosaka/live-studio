package app.livecaster.store

import android.content.ContentResolver
import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.StatFs
import android.provider.OpenableColumns
import app.livecaster.core.LiveCasterJson
import app.livecaster.media.overlay.FrameSequence
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerializationException

enum class AssetKind { IMAGE, MOTION, VIDEO, SOUND }

/** 取り込んだ素材1つ（F-36）。[title] は元のファイル名。 */
data class Asset(val id: String, val kind: AssetKind, val title: String, val bytes: Long, val addedAtMs: Long)

/** 取り込めなかった理由。 */
enum class ImportFailure { UNREADABLE, TOO_LARGE, NO_SPACE }

sealed interface ImportResult {
    /** [stilled] は、動く画像だが、大きすぎて止まった絵として取り込んだ。 */
    data class Done(val id: String, val stilled: Boolean = false) : ImportResult

    data class Failed(val cause: ImportFailure) : ImportResult
}

/**
 * 場面で使う画像・動画・音の置き場。端末のファイルを写して持つ（元が消えても配信の画面が欠けないように）。
 *
 * どの場面からも使われていなくても残す。消すのは利用者だけ（F-36）。
 */
class AssetStore(
    context: Context,
    private val directory: File,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    private val resolver = context.applicationContext.contentResolver
    private val listed = MutableStateFlow<List<Asset>>(emptyList())

    /** 新しい順。 */
    val assets: StateFlow<List<Asset>> = listed.asStateFlow()

    /** 名前の控えの読み書きを、1つずつにする。 */
    private val mutex = Mutex()

    /** 場面の `assetId` から中身を引く。 */
    fun file(assetId: String): File? =
        File(directory, assetId).takeIf { assetId.none { c -> c == '/' || c == '\\' } && !assetId.startsWith(".") && it.isFile }

    /** 途中でやめた写しかけを片づけて、一覧を作る。起動のときに呼ぶ。 */
    suspend fun load() = withContext(io) {
        mutex.withLock {
            directory.listFiles()?.filter { it.extension == "tmp" }?.forEach { it.delete() }
            refresh(titles())
        }
    }

    /** 画像を取り込む。向きを直し、配信の画面より大きいものは縮める。動く画像は、動かせる大きさならそのまま写す。 */
    suspend fun importImage(uri: Uri): ImportResult = withContext(io) {
        reading {
            val title = titleOf(uri)
            val type = resolver.getType(uri)
            // 動く画像かは、開いてみないと分からない。動くことのある形だけ、先に写して確かめる。
            if (type == null || type == "image/gif" || type == "image/webp") {
                val copied = copy(uri, FrameSequence.MAX_BYTES)
                if (copied != null) {
                    val moving = FrameSequence.open(copied) != null
                    if (moving) return@reading ImportResult.Done(place(copied, if (type == "image/gif") "gif" else "webp", title))
                    try {
                        val animated = isAnimated(copied)
                        return@reading ImportResult.Done(placeStill(ImageDecoder.createSource(copied), title), stilled = animated)
                    } finally {
                        copied.delete()
                    }
                }
            }
            ImportResult.Done(placeStill(ImageDecoder.createSource(resolver, uri), title), stilled = type == "image/gif")
        }
    }

    /** 配布の素材（[title]）。 */
    suspend fun importImage(file: File, title: String): ImportResult =
        withContext(io) { reading { ImportResult.Done(placeStill(ImageDecoder.createSource(file), title)) } }

    suspend fun importVideo(uri: Uri): ImportResult = importWhole(uri, "video", MAX_VIDEO_BYTES)

    /** 通知の音と、並べて流す曲。 */
    suspend fun importSound(uri: Uri, maxBytes: Long = MAX_SOUND_BYTES): ImportResult = importWhole(uri, "audio", maxBytes)

    /** 種類を選ばずに取り込む。 */
    suspend fun importAny(uri: Uri): ImportResult {
        val type = withContext(io) {
            try {
                resolver.getType(uri).orEmpty()
            } catch (_: RuntimeException) {
                ""
            }
        }
        return when {
            type.startsWith("video/") -> importVideo(uri)
            type.startsWith("audio/") || type == "application/ogg" -> importSound(uri, MAX_VIDEO_BYTES)
            type.startsWith("image/") -> importImage(uri)
            else -> ImportResult.Failed(ImportFailure.UNREADABLE)
        }
    }

    suspend fun remove(assetId: String) = withContext(io) {
        mutex.withLock {
            file(assetId)?.delete()
            val rest = titles() - assetId
            save(rest)
            refresh(rest)
        }
    }

    private suspend fun importWhole(uri: Uri, extension: String, maxBytes: Long): ImportResult = withContext(io) {
        reading {
            val title = titleOf(uri)
            val copied = copy(uri, maxBytes)
            when {
                copied == null -> ImportResult.Failed(ImportFailure.TOO_LARGE)
                copied.length() == 0L -> {
                    copied.delete()
                    ImportResult.Failed(ImportFailure.UNREADABLE)
                }
                else -> ImportResult.Done(place(copied, extension, title))
            }
        }
    }

    private class NoSpace : IOException()

    /** 選んだ先のアプリは、自分の中の失敗をそのまま投げてくることがある。 */
    private suspend fun reading(body: suspend () -> ImportResult): ImportResult = try {
        body()
    } catch (_: NoSpace) {
        ImportResult.Failed(ImportFailure.NO_SPACE)
    } catch (_: IOException) {
        ImportResult.Failed(ImportFailure.UNREADABLE)
    } catch (e: RuntimeException) {
        if (e is java.util.concurrent.CancellationException) throw e
        ImportResult.Failed(ImportFailure.UNREADABLE)
    }

    private fun titleOf(uri: Uri): String {
        val name = if (uri.scheme == ContentResolver.SCHEME_FILE) uri.lastPathSegment else resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
        return name.orEmpty().substringBeforeLast('.').take(MAX_TITLE)
    }

    /** 写しかけの名前で写す。[maxBytes] を超えたら null。録画が続けられなくなるほど、空きを使わない。 */
    private fun copy(uri: Uri, maxBytes: Long): File? {
        val temporary = temporary()
        var done = false
        try {
            val input = resolver.openInputStream(uri) ?: throw IOException("開けない")
            input.use {
                temporary.outputStream().use { out ->
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        if (total > maxBytes) return null
                        if (total > LARGE_BYTES && StatFs(directory.path).availableBytes < KEEP_FREE_BYTES) throw NoSpace()
                        out.write(buffer, 0, count)
                    }
                }
            }
            done = true
            return temporary
        } finally {
            if (!done) temporary.delete()
        }
    }

    private suspend fun placeStill(source: ImageDecoder.Source, title: String): String {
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
        val temporary = temporary()
        temporary.outputStream().use { out ->
            bitmap.compress(if (bitmap.hasAlpha()) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG, 92, out)
        }
        return place(temporary, if (bitmap.hasAlpha()) "png" else "jpg", title)
    }

    private fun isAnimated(file: File): Boolean {
        var animated = false
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(file)) { decoder, info, _ ->
            animated = info.isAnimated
            decoder.setTargetSize(1, 1)
        }
        return animated
    }

    private fun temporary(): File {
        directory.mkdirs()
        return File(directory, "${UUID.randomUUID()}.tmp")
    }

    private suspend fun place(temporary: File, extension: String, title: String): String = mutex.withLock {
        val name = "${temporary.nameWithoutExtension}.$extension"
        if (!temporary.renameTo(File(directory, name))) {
            temporary.delete()
            throw IOException("置けない")
        }
        val all = titles() + (name to title)
        save(all)
        refresh(all)
        name
    }

    // ---- 一覧。中身はファイルそのものが正で、控えには名前だけを持つ。

    private val index = File(directory, ".titles.json")

    private fun titles(): Map<String, String> = try {
        LiveCasterJson.decodeFromString<Map<String, String>>(index.readText())
    } catch (_: IOException) {
        emptyMap()
    } catch (_: SerializationException) {
        emptyMap()
    }

    /** 名前を残せなくても、素材は使える。 */
    private fun save(titles: Map<String, String>) {
        try {
            index.writeText(LiveCasterJson.encodeToString(titles))
        } catch (_: IOException) {
            index.delete()
        }
    }

    private fun refresh(titles: Map<String, String>) {
        listed.value = directory.listFiles().orEmpty().mapNotNull { file ->
            val kind = KINDS[file.extension] ?: return@mapNotNull null
            Asset(file.name, kind, titles[file.name].orEmpty(), file.length(), file.lastModified())
        }.sortedByDescending { it.addedAtMs }
    }

    companion object {
        private val KINDS = mapOf(
            "png" to AssetKind.IMAGE,
            "jpg" to AssetKind.IMAGE,
            "gif" to AssetKind.MOTION,
            "webp" to AssetKind.MOTION,
            "video" to AssetKind.VIDEO,
            "audio" to AssetKind.SOUND,
        )
        private const val MAX_SIDE = 1920
        private const val MAX_TITLE = 60

        /** 通知の音は、鳴らすときに全部を開いて持つので短いものだけ。 */
        const val MAX_SOUND_BYTES = 5L * 1024 * 1024
        const val MAX_VIDEO_BYTES = 1024L * 1024 * 1024

        /** これより小さいものは、空きを見ずに写す。 */
        private const val LARGE_BYTES = 10L * 1024 * 1024

        /** 録画を止める境目（`RecordingConfig.minFreeBytes`）より多めに残す。 */
        private const val KEEP_FREE_BYTES = 1_500_000_000L
    }
}
