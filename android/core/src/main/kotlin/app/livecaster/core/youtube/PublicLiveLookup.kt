package app.livecaster.core.youtube

import java.net.URI
import java.net.URISyntaxException
import java.net.URLDecoder

/** 公開中の配信。[liveChatId] が null なら、まだ始まっていない・終わった・コメントが無効のどれか。 */
data class PublicLive(
    val videoId: String,
    val title: String,
    val liveChatId: String?,
    val concurrentViewers: Long? = null,
) {
    val watchUrl: String get() = "https://www.youtube.com/watch?v=$videoId"
}

/**
 * ログインなしで、動画の URL からコメント欄を見つける。見つけた [PublicLive.liveChatId] を、
 * 同じ [ApiCredential.Key] で作った [app.livecaster.core.chat.YouTubeChatSource] に渡せば、コメントを読める。
 * 非公開・メンバー限定の配信は読めない（[LiveApiError.NOT_FOUND]）。送信・非表示・追放にはログインが要る。
 */
class PublicLiveLookup(
    transport: HttpTransport,
    key: ApiCredential.Key,
    quota: QuotaLedger,
    origin: String,
) {
    private val http = YouTubeHttp(transport, key, quota, origin)

    /** [urlOrId] は動画の URL か ID。読めない形なら、要求を送らずに [LiveApiError.INVALID_REQUEST]。 */
    suspend fun find(urlOrId: String): PublicLive {
        val id = YouTubeUrl.videoId(urlOrId) ?: throw LiveApiException(LiveApiError.INVALID_REQUEST, "invalidVideoUrl")
        val item = http.get(ApiMethod.VIDEOS_LIST, "videos", "part" to "id,snippet,liveStreamingDetails", "id" to id)
            .items().firstOrNull() ?: throw LiveApiException(LiveApiError.NOT_FOUND, "videoNotFound")
        val live = item.child("liveStreamingDetails")
        return PublicLive(
            videoId = id,
            title = item.child("snippet").text("title").orEmpty(),
            liveChatId = live.text("activeLiveChatId"),
            concurrentViewers = live.text("concurrentViewers")?.toLongOrNull(),
        )
    }
}

object YouTubeUrl {
    private val ID = Regex("[A-Za-z0-9_-]{11}")
    private val PATHS = setOf("live", "shorts", "embed", "v")

    /** 共有・ブラウザ・埋め込み・Studio のどの形の URL からでも動画の ID を取り出す。違うサイトの URL や、読めない形なら null。 */
    fun videoId(urlOrId: String): String? {
        val text = urlOrId.trim()
        if (ID.matches(text)) return text
        val uri = try {
            URI(if ("://" in text) text else "https://$text")
        } catch (_: URISyntaxException) {
            return null
        }
        if (uri.scheme?.lowercase() !in setOf("http", "https")) return null
        val host = uri.host?.lowercase() ?: return null
        val path = uri.path.orEmpty().split('/').filter(String::isNotEmpty)
        val id = when {
            host == "youtu.be" -> path.firstOrNull()
            host == "studio.youtube.com" -> path.getOrNull(1).takeIf { path.firstOrNull() == "video" }
            host == "youtube.com" || host.endsWith(".youtube.com") -> when (path.firstOrNull()) {
                "watch" -> queryValue(uri.rawQuery, "v")
                in PATHS -> path.getOrNull(1)
                else -> null
            }
            else -> null
        }
        return id?.takeIf(ID::matches)
    }

    private fun queryValue(query: String?, name: String): String? = query.orEmpty().split('&')
        .firstOrNull { it.startsWith("$name=") }
        ?.let { runCatching { URLDecoder.decode(it.substringAfter('='), Charsets.UTF_8.name()) }.getOrNull() }
}
