package app.livecaster.store

import app.livecaster.core.metrics.SessionInsights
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
    /** 落ちる少し前までの移り変わり。 */
    val insights: SessionInsights? = null,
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
    /** 視聴者数・コメント・投げ銭の移り変わり（F-34）。[RecapStore.KEEP_YOUTUBE_MS] を過ぎたら消す。 */
    val insights: SessionInsights? = null,
) {
    val id: String get() = summary.header.sessionId
}

@Serializable
private data class RecapFile(val recaps: List<Recap> = emptyList())

class RecapStore(directory: File, io: CoroutineDispatcher = Dispatchers.IO, private val epochMs: () -> Long = System::currentTimeMillis) {
    private val file = JsonFile(File(directory, "recaps.json"), RecapFile.serializer(), io)
    private val items = MutableStateFlow<List<Recap>>(emptyList())

    /** 新しい順。 */
    val recaps: StateFlow<List<Recap>> = items.asStateFlow()

    suspend fun load() {
        val saved = file.read()?.recaps.orEmpty()
        val old = epochMs() - KEEP_YOUTUBE_MS
        val kept = saved.map { if (it.summary.header.startedAtEpochMs < old) it.withoutYouTube() else it }
        if (kept != saved) file.write(RecapFile(kept))
        items.value = kept
    }

    /** YouTube から受け取ったもの（題・URL・数）を、全部の回から消す。ログアウトして、許可を取り消したとき。 */
    suspend fun forgetYouTube() {
        items.value = file.update { current -> RecapFile(current?.recaps.orEmpty().map { it.withoutYouTube() }) }.recaps
    }

    private fun Recap.withoutYouTube() = copy(title = "", watchUrl = null, insights = null, summary = summary.copy(peakViewers = null, chatReceived = 0))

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

    companion object {
        private const val MAX = 30

        /** YouTube API の決まりで、受け取ったものを許可の確かめ直しなしに持っていてよい長さ。 */
        const val KEEP_YOUTUBE_MS = 30 * 24 * 60 * 60_000L
    }
}
