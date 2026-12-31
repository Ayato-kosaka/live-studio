package app.livecaster.core.scene

import app.livecaster.core.AtomicTextFile
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * [SceneStore] のファイル版。[file] ごとに1つだけ作る。
 *
 * 読めなかった保存は `<元の名前>.unreadable-1` から順に番号を付けて残す。平文のウィジェットの URL には鍵が入っているので、抜いておく。
 */
class FileSceneStore(
    private val file: File,
    private val initial: SceneCollection = defaultScenes(),
    private val io: CoroutineDispatcher = Dispatchers.IO,
    /** ウィジェットの URL を、書くときと読むときに替える。 */
    private val urlToWrite: (Scene, Layer.Widget) -> String = { _, widget -> widget.url },
    private val urlToRead: (String) -> String = { it },
) : SceneStore {
    private val mutex = Mutex()

    /** 読めない保存が元の場所に残っている。上書きする前に、必ず別名へ移す。 */
    private var unreadable = false

    override suspend fun load(): SceneCollection = locked {
        asides().forEach(::dropUrls)
        if (!file.exists()) return@locked initial
        try {
            SceneCodec.decode(file.readText(), urlToRead).also { unreadable = false }
        } catch (_: SceneFormatException) {
            unreadable = true
            try {
                setAside()
            } catch (_: IOException) {
                // 移せなくても、配信は始められるようにする。次の保存でもう一度移す。
            }
            initial
        } catch (_: IOException) {
            unreadable = true
            initial
        }
    }

    /** @throws IOException 書けなかった。前の保存は残っている。 */
    override suspend fun save(collection: SceneCollection) = locked {
        val text = SceneCodec.encode(collection, urlToWrite)
        if (unreadable) setAside()
        AtomicTextFile.write(file, text)
    }

    /** 前の版が、ウィジェットの URL を抜かずに残した「読めない保存」から抜く。[load] を呼べば要らない。 */
    suspend fun cleanAsides() = locked { asides().forEach(::dropUrls) }

    private suspend fun <T> locked(block: () -> T): T = mutex.withLock { withContext(io) { block() } }

    private fun setAside() {
        if (file.exists()) {
            val aside = generateSequence(1) { it + 1 }
                .map { File(file.absoluteFile.parentFile, "${file.name}.unreadable-$it") }
                .first { !it.exists() }
            Files.move(file.toPath(), aside.toPath(), StandardCopyOption.ATOMIC_MOVE)
            dropUrls(aside)
        }
        unreadable = false
    }

    private fun asides(): List<File> = file.absoluteFile.parentFile?.listFiles { f -> f.name.startsWith("${file.name}.unreadable-") }.orEmpty().toList()

    /** 鍵だけを抜いて、場面の形は残す。書き直せなければ、鍵を残すより手放す。 */
    private fun dropUrls(aside: File) {
        try {
            val text = aside.readText()
            val clean = PLAIN_URL.replace(text, "$1")
            if (clean != text) AtomicTextFile.write(aside, clean)
        } catch (_: IOException) {
            aside.delete()
        }
    }

    companion object {
        /** `"url":` の値。途中で切れていても当たる。鍵の番号（`secret:`）は残す。 */
        private val PLAIN_URL = Regex("""("url"\s*:\s*")(?!secret:)[^"\\]*+(?:\\.[^"\\]*+)*+""")

        /** カメラだけの場面1つ。 */
        fun defaultScenes(name: String = "カメラ", orientation: Orientation = Orientation.PORTRAIT): SceneCollection {
            val scene = Scene(id = "main", name = name, orientation = orientation)
            return SceneCollection(activeSceneId = scene.id, scenes = listOf(scene))
        }
    }
}
