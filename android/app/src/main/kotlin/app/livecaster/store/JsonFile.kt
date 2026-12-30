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

/** JSON を1つ入れておくファイル。途中で落ちても前の中身が残る。読めないときは null を返し、呼ぶ側が既定値から始める。 */
class JsonFile<T : Any>(
    file: File,
    private val serializer: KSerializer<T>,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    private val file = AtomicFile(file)
    private val mutex = Mutex()

    suspend fun read(): T? = mutex.withLock { withContext(io) { readNow() } }

    suspend fun write(value: T): Boolean = mutex.withLock { withContext(io) { writeNow(value) } }

    suspend fun update(transform: (T?) -> T): T = mutex.withLock {
        withContext(io) { transform(readNow()).also(::writeNow) }
    }

    suspend fun delete() = mutex.withLock { withContext(io) { file.delete() } }

    private fun readNow(): T? = try {
        LiveCasterJson.decodeFromString(serializer, file.readFully().decodeToString())
    } catch (_: FileNotFoundException) {
        null
    } catch (_: IOException) {
        null
    } catch (_: IllegalArgumentException) {
        null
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
}
