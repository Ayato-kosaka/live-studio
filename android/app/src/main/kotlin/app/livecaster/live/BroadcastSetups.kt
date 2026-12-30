package app.livecaster.live

import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.BroadcastSetup
import app.livecaster.core.youtube.BroadcastSetupApi
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.NewBroadcast
import app.livecaster.core.youtube.ThumbnailImage
import java.io.File
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** 枠の設定のうち、別々に送り、別々に失敗するもの。 */
enum class SetupPart {
    /** 遅延と巻き戻し。 */
    PLAYBACK,

    /** 説明と分類。 */
    DETAILS,
    THUMBNAIL,
}

/** 枠の設定（F-31）を当てる。どれも配信に欠かせないものではないので、失敗しても投げず、できなかったものを返す。 */
class BroadcastSetups(
    private val api: BroadcastSetupApi,
    /** 回線の一時的な失敗のあと、やり直すまでの間。画面で待つときは短くする。 */
    private val retryMs: List<Long> = listOf(5_000L, 30_000L),
) {
    /** 映像を送り始めた後は変えられないもの。始めるのを待たせないように、長くは待たない。 */
    suspend fun beforeStart(id: String, setup: BroadcastSetup): Set<SetupPart> {
        if (!setup.changesPlayback) return emptySet()
        val done = try {
            withTimeoutOrNull(BEFORE_START_MS) {
                api.applyPlayback(id, setup.latency, setup.dvr)
                true
            } == true
        } catch (_: LiveApiException) {
            false
        }
        return if (done) emptySet() else setOf(SetupPart.PLAYBACK)
    }

    /** 配信中でも変えられるもの。配信が始まってから、裏で当てる。説明は枠を作るときに入れてある。 */
    suspend fun afterStart(id: String, setup: BroadcastSetup, thumbnail: File?): Set<SetupPart> = buildSet {
        val category = setup.categoryId
        if (category != null && !attempt { api.applyDetails(id, setup.description, category) }) add(SetupPart.DETAILS)
        if (thumbnail != null) {
            val image = read(thumbnail)
            if (image == null || !attempt { api.setThumbnail(id, image) }) add(SetupPart.THUMBNAIL)
        }
    }

    private suspend fun read(file: File): ThumbnailImage? = withContext(Dispatchers.IO) {
        try {
            ThumbnailImage(file.readBytes())
        } catch (_: IOException) {
            null
        } catch (_: IllegalArgumentException) {
            null
        }
    }

    /** 回線の一時的な失敗だけ、間を空けてやり直す。 */
    private suspend fun attempt(action: suspend () -> Unit): Boolean {
        for (waitMs in retryMs) {
            try {
                action()
                return true
            } catch (e: LiveApiException) {
                if (e.error != LiveApiError.TRANSIENT) return false
            }
            delay(waitMs)
        }
        return try {
            action()
            true
        } catch (_: LiveApiException) {
            false
        }
    }

    private companion object {
        const val BEFORE_START_MS = 10_000L
    }
}

/** 予約した枠と、できなかった設定。 */
data class PlannedBroadcast(val broadcast: Broadcast, val problems: Set<SetupPart>)

/** 予約を作る。枠を作れなければ [LiveApiException]。途中で取り消されたら、作った枠を残さない。 */
suspend fun MadeBroadcasts.plan(setups: BroadcastSetups, request: NewBroadcast, setup: BroadcastSetup, thumbnail: File?): PlannedBroadcast {
    val made = create(request.copy(description = setup.description))
    return try {
        PlannedBroadcast(made, setups.beforeStart(made.id, setup) + setups.afterStart(made.id, setup, thumbnail)).also { used(made.id) }
    } catch (e: CancellationException) {
        discard(made.id)
        throw e
    }
}
