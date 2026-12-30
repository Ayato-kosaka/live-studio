package app.livecaster.core.profile

import app.livecaster.core.AtomicTextFile
import app.livecaster.core.LiveCasterJson
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException

/** [ProfileStore] のファイル版。[file] ごとに1つだけ作る。 */
class FileProfileStore(
    private val file: File,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) : ProfileStore {
    private val mutex = Mutex()

    override suspend fun load(): StreamProfile = locked { read() }

    override suspend fun save(profile: StreamProfile) = locked { write(profile) }

    override suspend fun reset() = locked { write(StreamProfile(enabled = read().enabled)) }

    private suspend fun <T> locked(block: () -> T): T = mutex.withLock { withContext(io) { block() } }

    private fun read(): StreamProfile = try {
        LiveCasterJson.decodeFromString(StreamProfile.serializer(), file.readText())
            .takeIf { it.version <= StreamProfile.VERSION }
            ?: StreamProfile()
    } catch (_: IOException) {
        StreamProfile()
    } catch (_: IllegalArgumentException) {
        // 形が壊れている（SerializationException もこの仲間）。学び直せるので、残さず作り直す。
        StreamProfile()
    }

    private fun write(profile: StreamProfile) =
        AtomicTextFile.write(file, LiveCasterJson.encodeToString(StreamProfile.serializer(), profile))
}
