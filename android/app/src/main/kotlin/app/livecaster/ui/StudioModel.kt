package app.livecaster.ui

import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.net.Uri
import android.util.LruCache
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.livecaster.AppGraph
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.youtube.AdSchedule
import app.livecaster.core.youtube.AdStatus
import app.livecaster.core.youtube.Broadcast
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.Moderator
import app.livecaster.core.youtube.NewBroadcast
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.VideoCategory
import app.livecaster.live.BroadcastSetups
import app.livecaster.live.SetupPart
import app.livecaster.live.plan
import app.livecaster.remote.Downloader
import app.livecaster.remote.Fetched
import app.livecaster.store.AppSettings
import app.livecaster.store.save
import java.io.IOException
import java.nio.ByteBuffer
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 開いたときに1回だけ読む一覧。読めるまでは [items] が null。 */
data class Listing<T>(val items: List<T>? = null, val loading: Boolean = false, val failed: Boolean = false)

/** 作りかけの予約。 */
data class PlanDraft(val title: String, val privacy: Privacy, val atEpochMs: Long)

/** 広告の板が見るもの。[status] が null のあいだは何も出さない。 */
data class AdsState(
    val broadcastId: String? = null,
    val status: AdStatus? = null,
    val busy: Boolean = false,
    /** 最後に入れた時刻（単調時計）。続けて押して、重ねて入れないため。 */
    val insertedAtMs: Long? = null,
)

/**
 * YouTube Studio にあたる操作（F-31〜F-35）の、画面の側。
 * どれも画面を開いたときだけ読み、失敗は知らせるだけで、配信には触らない。
 */
class StudioModel(
    private val graph: AppGraph,
    private val scope: CoroutineScope,
    private val say: (String) -> Unit,
) {
    private val api = graph.parts.studio
    private val live = graph.parts.liveApi
    val isAvailable = api != null && live != null
    val giftImages = GiftImages(graph.images)

    private val categoriesState = MutableStateFlow(Listing<VideoCategory>())
    val categories: StateFlow<Listing<VideoCategory>> = categoriesState.asStateFlow()

    private val plannedState = MutableStateFlow(Listing<Broadcast>())
    val planned: StateFlow<Listing<Broadcast>> = plannedState.asStateFlow()

    /** 作りかけの予約。くわしい設定を開いて戻っても消えないように、ここに持つ。 */
    var draft: PlanDraft? by mutableStateOf(null)

    private val pastState = MutableStateFlow(Listing<Broadcast>())
    val past: StateFlow<Listing<Broadcast>> = pastState.asStateFlow()

    private val moderatorsState = MutableStateFlow(Listing<Moderator>())
    val moderators: StateFlow<Listing<Moderator>> = moderatorsState.asStateFlow()

    private val adsState = MutableStateFlow(AdsState())
    val ads: StateFlow<AdsState> = adsState.asStateFlow()

    /** 配信が終わった。ほかの人の情報を残さない。 */
    fun broadcastEnded() {
        moderatorsState.value = Listing()
        adsState.value = AdsState()
        giftImages.clear()
    }

    /** チャンネルが替わった。前のチャンネルのものを出さない。 */
    fun accountChanged() {
        account++
        broadcastEnded()
        plannedState.value = Listing()
        draft = null
        pastState.value = Listing()
    }

    /** 前のチャンネルで頼んだ返事を、替わったあとの一覧に入れないための番号。 */
    private var account = 0

    private fun <T> load(into: MutableStateFlow<Listing<T>>, read: suspend () -> List<T>) {
        if (into.value.loading) return
        val asked = account
        into.update { it.copy(loading = true, failed = false) }
        scope.launch {
            val read = try {
                read()
            } catch (_: LiveApiException) {
                null
            }
            into.update { if (it.loading && asked == account) Listing(read ?: it.items, failed = read == null) else it }
        }
    }

    // ---- 予約と枠の設定（F-31）

    fun loadCategories() {
        val api = api ?: return
        if (categoriesState.value.items == null) load(categoriesState) { api.categories(region(), Locale.getDefault().language.ifBlank { "ja" }) }
    }

    /** 国の分からない端末では、日本の分類を出す。 */
    private fun region(): String = Locale.getDefault().country.takeIf { it.length == 2 } ?: "JP"

    fun loadPlanned() {
        val live = live ?: return
        load(plannedState) { live.upcomingBroadcasts().distinctBy { it.id }.sortedBy { it.scheduledStartMs ?: Long.MAX_VALUE } }
    }

    fun chooseThumbnail(uri: Uri) {
        scope.launch {
            val name = graph.thumbnails.import(uri)
            if (name == null) say("この画像は使えません") else save { it.copy(thumbnail = name) }
        }
    }

    fun clearThumbnail() {
        scope.launch {
            save { it.copy(thumbnail = null) }
            graph.thumbnails.clear()
        }
    }

    private suspend fun save(transform: (AppSettings) -> AppSettings) {
        if (!graph.settings.save(transform)) say("保存できませんでした")
    }

    /** 予約を作る。できたら true。設定の一部だけできなかったときは、作ったうえで知らせる。押したあとに板を閉じても、最後まで進める。 */
    suspend fun plan(draft: PlanDraft, madeForKids: Boolean, settings: AppSettings): Boolean =
        scope.async { planNow(draft, madeForKids, settings) }.await()

    private suspend fun planNow(draft: PlanDraft, madeForKids: Boolean, settings: AppSettings): Boolean {
        val setups = BroadcastSetups(api ?: return false, retryMs = listOf(2_000L))
        val made = try {
            graph.broadcasts.plan(
                setups,
                NewBroadcast(draft.title.trim(), draft.privacy, madeForKids, scheduledStartMs = draft.atEpochMs),
                settings.setup,
                graph.thumbnails.file(settings.thumbnail),
            )
        } catch (e: LiveApiException) {
            say(e.error.planProblem())
            return false
        }
        plannedState.update { all -> all.copy(items = (all.items.orEmpty().filter { it.id != made.broadcast.id } + made.broadcast).sortedBy { it.scheduledStartMs ?: Long.MAX_VALUE }) }
        say(made.problems.text() ?: "予約しました")
        return true
    }

    fun cancel(broadcast: Broadcast) {
        val api = api ?: return
        scope.launch {
            try {
                api.deleteBroadcast(broadcast.id)
                plannedState.update { all -> all.copy(items = all.items?.filter { it.id != broadcast.id }) }
                say("予約を取り消しました")
            } catch (_: LiveApiException) {
                say("取り消せませんでした")
            }
        }
    }

    // ---- 広告（F-32）

    /** 枠ごとに1回だけ読む。広告を使えないチャンネルでは、何も出さないまま終わる。 */
    fun loadAds(broadcastId: String) {
        val api = api ?: return
        if (adsState.value.broadcastId == broadcastId) return
        adsState.value = AdsState(broadcastId)
        scope.launch {
            try {
                val status = api.ads(broadcastId)
                adsState.update { if (it.broadcastId == broadcastId) it.copy(status = status) else it }
            } catch (_: LiveApiException) {
                // 次に板を開いたときに読み直す。
                adsState.update { if (it.broadcastId == broadcastId) AdsState() else it }
            }
        }
    }

    fun insertAd() = onAds("広告を入れられませんでした") { api, id ->
        api.insertAd(id)
        adsState.update { it.copy(insertedAtMs = graph.parts.clock.monotonicMs()) }
        say("広告を入れました")
    }

    fun setAdSchedule(schedule: AdSchedule) = onAds("広告の間隔を変えられませんでした") { api, id ->
        val status = api.setAdSchedule(id, schedule)
        adsState.update { it.copy(status = status) }
    }

    private fun onAds(failure: String, action: suspend (app.livecaster.core.youtube.AdsApi, String) -> Unit) {
        val api = api ?: return
        val id = adsState.value.broadcastId ?: return
        if (adsState.value.busy) return
        adsState.update { it.copy(busy = true) }
        scope.launch {
            try {
                action(api, id)
            } catch (_: LiveApiException) {
                say(failure)
            }
            adsState.update { it.copy(busy = false) }
        }
    }

    // ---- 管理者（F-33）

    /** 1回50単位かかるので、配信のあいだは1回だけ読む。 */
    fun loadModerators(chatId: String) {
        val api = api ?: return
        if (moderatorsState.value.items == null) load(moderatorsState) { api.moderators(chatId) }
    }

    fun appoint(chatId: String, author: ChatAuthor) {
        val api = api ?: return
        scope.launch {
            try {
                val added = api.addModerator(chatId, author.channelId)
                moderatorsState.update { all -> all.copy(items = all.items?.let { list -> list.filter { it.channelId != added.channelId } + added }) }
                say("モデレーターにしました")
            } catch (_: LiveApiException) {
                say("モデレーターにできませんでした")
            }
        }
    }

    fun dismiss(moderator: Moderator) {
        val api = api ?: return
        scope.launch {
            try {
                api.removeModerator(moderator.id)
                moderatorsState.update { all -> all.copy(items = all.items?.filter { it.id != moderator.id }) }
                say("モデレーターから外しました")
            } catch (_: LiveApiException) {
                say("外せませんでした")
            }
        }
    }

    // ---- 履歴（F-34）

    fun loadPast() {
        val api = api ?: return
        if (pastState.value.items == null) load(pastState) { api.pastBroadcasts().distinctBy { it.id } }
    }

    // ---- ログインなしのコメント（F-35）

    /** 読み始められたら null、だめなら理由。 */
    suspend fun readPublicChat(url: String): String? = try {
        if (graph.controller.readPublicChat(url) == null) "この動画には、読めるチャットがありません。" else null
    } catch (e: LiveApiException) {
        when (e.error) {
            LiveApiError.INVALID_REQUEST -> "YouTube の動画の URL を入れてください。"
            LiveApiError.NOT_FOUND -> "この動画は見つかりません。公開の配信だけ読めます。"
            LiveApiError.QUOTA_EXCEEDED, LiveApiError.RATE_LIMITED -> "今日はこれ以上読めません。"
            else -> "YouTube につながりません。"
        }
    }
}

private fun LiveApiError.planProblem(): String = when (this) {
    LiveApiError.QUOTA_EXCEEDED, LiveApiError.RATE_LIMITED -> "今日は YouTube の上限に達しました"
    LiveApiError.UNAUTHORIZED -> "ログインし直してください"
    LiveApiError.LIVE_NOT_ENABLED -> "YouTube でライブ配信を有効にしてください"
    else -> "予約できませんでした"
}

/** できなかった設定を短く。無ければ null。 */
fun Set<SetupPart>.text(): String? = if (isEmpty()) {
    null
} else {
    sorted().joinToString("・", postfix = "を設定できませんでした") {
        when (it) {
            SetupPart.PLAYBACK -> "遅延と巻き戻し"
            SetupPart.DETAILS -> "カテゴリ"
            SetupPart.THUMBNAIL -> "サムネイル"
        }
    }
}

/** ギフトの絵。配信中のメモリと通信を増やさないように、小さくして少しだけ持つ。 */
class GiftImages(private val downloader: Downloader) {
    private val cache = object : LruCache<String, Bitmap>(MAX_CACHE_BYTES) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.byteCount
    }
    private val refused = LruCache<String, Boolean>(64)

    fun cached(url: String): Bitmap? = cache[url]

    /** 取れなければ null。同じ絵を何度も取りに行かない。 */
    suspend fun get(url: String): Bitmap? {
        cache[url]?.let { return it }
        if (refused[url] == true) return null
        return withContext(Dispatchers.IO) {
            try {
                val body = (downloader.get(url, null, MAX_DOWNLOAD_BYTES) as? Fetched.Fresh)?.body ?: throw IOException("届いていない")
                ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(body))) { decoder, info, _ ->
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    val scale = SIZE_PX.toFloat() / maxOf(info.size.width, info.size.height)
                    if (scale < 1f) decoder.setTargetSize((info.size.width * scale).toInt().coerceAtLeast(1), (info.size.height * scale).toInt().coerceAtLeast(1))
                }.also { cache.put(url, it) }
            } catch (_: IOException) {
                refused.put(url, true)
                null
            }
        }
    }

    fun clear() {
        cache.evictAll()
        refused.evictAll()
    }

    private companion object {
        const val SIZE_PX = 144
        const val MAX_CACHE_BYTES = 2 * 1024 * 1024
        const val MAX_DOWNLOAD_BYTES = 1024 * 1024
    }
}
