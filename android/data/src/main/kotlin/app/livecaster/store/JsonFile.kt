package app.livecaster.store

import android.util.AtomicFile
import app.livecaster.core.LiveCasterJson
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.KSerializer
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException

/** JSON を1つ入れておくファイル。途中で落ちても前の中身が残る。 */
class JsonFile<T : Any>(
    file: File,
    private val serializer: KSerializer<T>,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    private val file = AtomicFile(file)
    private val mutex = Mutex()

    internal sealed interface Content<out T> {
        data class Read<T>(val value: T) : Content<T>

        data object Absent : Content<Nothing>

        /** いまは読めない。もう一度読めば読めるかもしれない。 */
        data object Unavailable : Content<Nothing>

        /** 形が壊れている。 */
        data object Broken : Content<Nothing>
    }

    /** 無い・読めないときは null。呼ぶ側が既定値から始める。 */
    suspend fun read(): T? = (open() as? Content.Read)?.value

    internal suspend fun open(): Content<T> = mutex.withLock { withContext(io) { readNow() } }

    suspend fun write(value: T): Boolean = mutex.withLock { withContext(io) { writeNow(value) } }

    /** 読んで、直して書く。いまは読めないだけのときは、前の中身を消さないように、書かずに false。 */
    suspend fun update(transform: (T?) -> T): Boolean = mutex.withLock {
        withContext(io) {
            when (val content = readNow()) {
                is Content.Read -> writeNow(transform(content.value))
                Content.Absent, Content.Broken -> writeNow(transform(null))
                Content.Unavailable -> false
            }
        }
    }

    suspend fun delete() = mutex.withLock { withContext(io) { file.delete() } }

    /** 読めないものを `<名前>.unreadable` に移して残す。 */
    internal suspend fun setAside() = mutex.withLock {
        withContext(io) {
            val aside = File(file.baseFile.path + UNREADABLE)
            file.baseFile.renameTo(aside) && aside.setLastModified(System.currentTimeMillis())
        }
    }

    private fun readNow(): Content<T> = try {
        Content.Read(LiveCasterJson.decodeFromString(serializer, file.readFully().decodeToString()))
    } catch (_: FileNotFoundException) {
        // 開けるファイルの数の上限などで開けないときも、この例外になる。
        if (file.baseFile.exists()) Content.Unavailable else Content.Absent
    } catch (_: IOException) {
        Content.Unavailable
    } catch (_: IllegalArgumentException) {
        Content.Broken
    }

    private fun writeNow(value: T): Boolean {
        val bytes = LiveCasterJson.encodeToString(serializer, value).encodeToByteArray()
        val out = try {
            file.baseFile.parentFile?.mkdirs()
            file.startWrite()
        } catch (_: IOException) {
            return false
        }
        return try {
            out.write(bytes)
            file.finishWrite(out)
            true
        } catch (_: IOException) {
            file.failWrite(out)
            false
        }
    }

    internal companion object {
        const val UNREADABLE = ".unreadable"
    }
}
