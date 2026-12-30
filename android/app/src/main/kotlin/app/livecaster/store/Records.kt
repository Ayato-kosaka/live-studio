package app.livecaster.store

import app.livecaster.core.metrics.SessionSummary
import app.livecaster.core.scene.Orientation
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import java.io.File

/**
 * 配信中の印。始めたときに書き、終えたときに消す。次に開いたときに残っていれば、途中で落ちている（「続きから」を出す）。
 * 配信キーは入れない。
 */
@Serializable
data class OpenSession(
    val sessionId: String,
    val startedAtEpochMs: Long,
    val destination: Destination,
    val orientation: Orientation,
    val broadcastId: String? = null,
    val title: String = "",
)

class OpenSessionStore(directory: File, io: CoroutineDispatcher = Dispatchers.IO) {
    private val file = JsonFile(File(directory, "open-session.json"), OpenSession.serializer(), io)

    suspend fun read(): OpenSession? = file.read()

    suspend fun write(session: OpenSession) {
        file.write(session)
    }

    suspend fun clear() = file.delete()
}

/** 終わった配信のまとめ（F-14）。コメントと投稿者は入れない。 */
@Serializable
data class Recap(
    val summary: SessionSummary,
    val title: String = "",
    val watchUrl: String? = null,
    /** 録画のファイル。端末の中の場所。 */
    val recordings: List<String> = emptyList(),
    /** 録画が途中で止まったとき true。 */
    val recordingInterrupted: Boolean = false,
    /** 終えるときに閉じられなかった配信枠。 */
    val leftOpenBroadcastId: String? = null,
) {
    val id: String get() = summary.header.sessionId
}

@Serializable
private data class RecapFile(val recaps: List<Recap> = emptyList())

class RecapStore(directory: File, io: CoroutineDispatcher = Dispatchers.IO) {
    private val file = JsonFile(File(directory, "recaps.json"), RecapFile.serializer(), io)
    private val items = MutableStateFlow<List<Recap>>(emptyList())

    /** 新しい順。 */
    val recaps: StateFlow<List<Recap>> = items.asStateFlow()

    suspend fun load() {
        items.value = file.read()?.recaps.orEmpty()
    }

    /** 足して、押し出された古い記録を返す（計測のファイルも消せるように）。 */
    suspend fun add(recap: Recap): List<Recap> {
        var dropped = emptyList<Recap>()
        items.value = file.update { current ->
            val all = listOf(recap) + current?.recaps.orEmpty().filter { it.id != recap.id }
            dropped = all.drop(MAX)
            RecapFile(all.take(MAX))
        }.recaps
        return dropped
    }

    suspend fun remove(id: String) {
        items.value = file.update { current -> RecapFile(current?.recaps.orEmpty().filter { it.id != id }) }.recaps
    }

    private companion object {
        const val MAX = 30
    }
}
