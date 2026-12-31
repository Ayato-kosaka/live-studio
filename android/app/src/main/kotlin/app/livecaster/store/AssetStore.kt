package app.livecaster.store

import android.content.ContentResolver
import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.StatFs
import android.provider.OpenableColumns
import app.livecaster.core.LiveCasterJson
import app.livecaster.data.StoredAsset
import app.livecaster.data.StudioStore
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
    /** 一覧の控え。中身はファイルそのものが正。 */
    private val catalog: StudioStore,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    private val resolver = context.applicationContext.contentResolver
    private val listed = MutableStateFlow<List<Asset>>(emptyList())

    /** 新しい順。 */
    val assets: StateFlow<List<Asset>> = listed.asStateFlow()

    /** ファイルと控えを、1つずつ変える。 */
    private val mutex = Mutex()

    /** 場面の `assetId` から中身を引く。 */
    fun file(assetId: String): File? =
        File(directory, assetId).takeIf { assetId.none { c -> c == '/' || c == '\\' } && !assetId.startsWith(".") && it.isFile }

    /** 途中でやめた写しかけを片づけて、一覧を作る。起動のときに呼ぶ。 */
    suspend fun load() = withContext(io) {
        mutex.withLock {
            directory.listFiles()?.filter { it.extension == "tmp" }?.forEach { it.delete() }
            val old = oldTitles()
            val found = directory.listFiles().orEmpty().mapNotNull { file ->
                KINDS[file.extension]?.let { Asset(file.name, it, old[file.name].orEmpty(), file.length(), file.lastModified()) }
            }
            val known = catalog.matchAssets(found.map { it.toStored() })
            // 移し終えたら、前の控えは要らない。
            if (known != null) index.delete()
            val titles = known.orEmpty().associate { it.id to it.title }
            show(found.map { it.copy(title = titles[it.id] ?: it.title) })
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

    /** 場面で使っていれば、消さずに false。 */
    suspend fun remove(assetId: String): Boolean = withContext(io) {
        mutex.withLock {
            catalog.removeAsset(assetId).also { removed ->
                if (removed) {
                    file(assetId)?.delete()
                    show(listed.value.filter { it.id != assetId })
                }
            }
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
        val file = File(directory, name)
        if (!temporary.renameTo(file)) {
            temporary.delete()
            throw IOException("置けない")
        }
        val asset = Asset(name, KINDS.getValue(extension), title, file.length(), file.lastModified())
        // 控えに残せなくても、素材は使える。次に開いたときに、ファイルから足す。
        catalog.addAsset(asset.toStored())
        show(listed.value + asset)
        name
    }

    private fun show(all: List<Asset>) {
        listed.value = all.sortedByDescending { it.addedAtMs }
    }

    private fun Asset.toStored() = StoredAsset(id, kind.name, title, bytes, addedAtMs)

    /** 前の版が、名前だけを控えていたファイル。 */
    private val index = File(directory, ".titles.json")

    private fun oldTitles(): Map<String, String> = try {
        LiveCasterJson.decodeFromString<Map<String, String>>(index.readText())
    } catch (_: IOException) {
        emptyMap()
    } catch (_: SerializationException) {
        emptyMap()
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
