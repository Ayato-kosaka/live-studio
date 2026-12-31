package app.livecaster.live

import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.BroadcastStatus
import app.livecaster.core.youtube.LiveApi
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.NewBroadcast
import app.livecaster.core.youtube.StudioApi
import app.livecaster.data.HistoryStore
import app.livecaster.store.JsonFile
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable

/** 作っただけで、まだ使っていない枠。 */
@Serializable
private data class MadeBroadcast(val id: String, val atEpochMs: Long)

@Serializable
private data class MadeBroadcastFile(val made: List<MadeBroadcast> = emptyList())

/**
 * このアプリが作った配信枠を、使い始めるまで預かる。始める・予約する途中でやめた枠を、チャンネルに空のまま残さないため。
 *
 * 作った枠は、使い始める（[used]）まで端末に控えておく。通信できなくて消せなかった枠も、途中で落ちた枠も、
 * 次にチャンネルを読めたとき（[sweep]）に消す。**続きから始めた枠や、前からある予約は、ここを通らないので消えない。**
 */
class MadeBroadcasts(
    directory: File,
    private val live: LiveApi?,
    private val studio: StudioApi?,
    /** 画面を閉じても続くもの。 */
    private val scope: CoroutineScope,
    private val epochMs: () -> Long,
    io: CoroutineDispatcher = Dispatchers.IO,
) {
    private val file = JsonFile(File(directory, "made-broadcasts.json"), MadeBroadcastFile.serializer(), io)

    /** いま始めている・予約している枠。[sweep] で消さない。 */
    private val inHand = ConcurrentHashMap.newKeySet<String>()

    /** 作れなければ [LiveApiException]。途中で取り消されても、頼んだ枠の番号は最後まで受け取り、消す。 */
    suspend fun create(request: NewBroadcast): Broadcast {
        val api = live ?: throw LiveApiException(LiveApiError.UNAUTHORIZED)
        val making = scope.async {
            try {
                val made = api.createBroadcast(request)
                inHand += made.id
                file.update { MadeBroadcastFile(it?.made.orEmpty() + MadeBroadcast(made.id, epochMs())) }
                Result.success(made)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // 思わぬ失敗も、頼んだ側へ渡す。ここで投げると、画面を閉じても続くほかの仕事まで止まる。
                Result.failure(e)
            }
        }
        return try {
            making.await().getOrThrow()
        } catch (e: CancellationException) {
            scope.launch { making.await().onSuccess { discard(it.id) } }
            throw e
        }
    }

    /** 使い始めた。もう消さない。 */
    suspend fun used(id: String) {
        forget(id)
        inHand -= id
    }

    /** 使わなかった。待たずに消しに行く。 */
    fun discard(id: String) {
        scope.launch {
            if (remove(id, endLive = true)) forget(id)
            inHand -= id
        }
    }

    /** 前に消せなかった枠を消す。チャンネルを読めたときに呼ぶ。配信中の枠は、続きから続けられるように残す。 */
    suspend fun sweep() {
        forgetExpired()
        val left = file.read()?.made.orEmpty().filter { it.id !in inHand }
        for (made in left) if (remove(made.id, endLive = false)) forget(made.id)
    }

    /** ずっと消しに行けなかった枠の番号も、期限が来たら持ち続けない。 */
    suspend fun forgetExpired() {
        val old = file.read()?.made.orEmpty().filter { epochMs() - it.atEpochMs !in -HistoryStore.CLOCK_SLACK_MS until HistoryStore.KEEP_YOUTUBE_MS }
        old.forEach { forget(it.id) }
    }

    /** ログアウトした。もう消しに行けないので、番号も持ち続けない。 */
    suspend fun forgetYouTube() = file.delete()

    private suspend fun forget(id: String) {
        val left = file.read()?.made ?: return
        if (left.none { it.id == id }) return
        file.update { MadeBroadcastFile(it?.made.orEmpty().filter { made -> made.id != id }) }
    }

    /** もう気にしなくてよければ true。映像が届いて始まっていた枠は消せないので、[endLive] なら終える。 */
    private suspend fun remove(id: String, endLive: Boolean): Boolean {
        val live = live ?: return false
        return try {
            when (live.broadcast(id).status) {
                BroadcastStatus.LIVE_STARTING, BroadcastStatus.LIVE -> if (endLive) live.complete(id)
                BroadcastStatus.COMPLETE, BroadcastStatus.REVOKED -> Unit
                else -> (studio ?: return false).deleteBroadcast(id)
            }
            true
        } catch (e: LiveApiException) {
            e.error == LiveApiError.NOT_FOUND
        }
    }
}
