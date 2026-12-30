package app.livecaster.core.chat

import app.livecaster.core.Clock
import app.livecaster.core.youtube.ApiCredential
import app.livecaster.core.youtube.ApiFailure
import app.livecaster.core.youtube.HttpMethod
import app.livecaster.core.youtube.HttpRequest
import app.livecaster.core.youtube.HttpResponse
import app.livecaster.core.youtube.HttpTransport
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.YOUTUBE_API_ORIGIN
import app.livecaster.core.youtube.apiUrl
import app.livecaster.core.youtube.authorize
import app.livecaster.core.youtube.bodyText
import app.livecaster.core.youtube.failureOf
import app.livecaster.core.youtube.parseFailure
import app.livecaster.core.youtube.toLiveApiError
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.FlowCollector
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOn
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import java.io.IOException
import java.io.InterruptedIOException

/**
 * YouTube Data API による [ChatSource]。
 *
 * [credential] が [ApiCredential.Key] なら、ログインなしで公開の配信のコメントを読む。
 * 出所: https://developers.google.com/youtube/v3/live/docs/liveChatMessages/streamList （2026-12-30 確認）
 */
class YouTubeChatSource(
    override val kind: ChatSource.Kind,
    private val transport: HttpTransport,
    private val credential: ApiCredential,
    private val clock: Clock,
    private val origin: String = YOUTUBE_API_ORIGIN,
    /** 金額・お知らせ・スタンプの説明の言葉。 */
    private val language: String = "ja",
    private val dispatcher: CoroutineDispatcher = Dispatchers.Default,
) : ChatSource {
    override fun open(liveChatId: String, pageToken: String?): Flow<ChatPage> = flow {
        val isStream = kind == ChatSource.Kind.STREAM
        val url = apiUrl(
            origin,
            if (isStream) "liveChat/messages/stream" else "liveChat/messages",
            listOf(
                "part" to "id,snippet,authorDetails",
                "liveChatId" to liveChatId,
                "hl" to language,
                "maxResults" to PAGE_SIZE.toString(),
                "pageToken" to pageToken,
            ),
        )
        try {
            val authorization = credential.authorize()
            val request = HttpRequest(
                HttpMethod.GET, url,
                // 圧縮すると、途中の機器や圧縮器が溜めてから出すことがあり、低遅延の意味がなくなる。
                headers = authorization.headers + if (isStream) mapOf("Accept-Encoding" to "identity") else emptyMap(),
                readTimeoutMs = if (isStream) STREAM_SILENCE_MS else POLL_SILENCE_MS,
                totalTimeoutMs = if (isStream) STREAM_TOTAL_MS else POLL_TOTAL_MS,
            )
            transport.execute(request) { response ->
                if (response.status !in 200..299) {
                    val failure = parseFailure(response.status, response.bodyText(), response.header("Retry-After"))
                    if (failure.toLiveApiError() == LiveApiError.UNAUTHORIZED) authorization.rejected()
                    throw failure.toChatException()
                }
                if (isStream) readStream(response) else emit(decode(response.bodyText()))
            }
        } catch (e: LiveApiException) {
            throw ChatSourceException(if (e.error == LiveApiError.TRANSIENT) ChatSourceError.TRANSIENT else ChatSourceError.UNAUTHORIZED, cause = e)
        } catch (e: IOException) {
            throw ChatSourceException(ChatSourceError.TRANSIENT, cause = e)
        }
    }.flowOn(dispatcher)

    private suspend fun FlowCollector<ChatPage>.readStream(response: HttpResponse) {
        val splitter = JsonObjectSplitter()
        while (true) {
            val chunk = try {
                response.read()
            } catch (e: InterruptedIOException) {
                // 静かなまま、サーバーが閉じる約10秒を過ぎた。コメントが無いだけか回線が死んだかはここでは分からないので、
                // 閉じられたのと同じに扱う。回線が死んでいれば、次に開くときに失敗する。
                if (splitter.isMidObject) throw e
                return
            }
            if (chunk == null) {
                if (splitter.isMidObject) throw IOException("応答が途中で終わった")
                return
            }
            val objects = try {
                splitter.feed(chunk)
            } catch (e: MalformedStreamException) {
                throw ChatSourceException(ChatSourceError.UNSUPPORTED, cause = e)
            }
            for (text in objects) emit(decode(text))
        }
    }

    private fun decode(text: String): ChatPage {
        // 200 で始まった後の失敗は、応答の並びの中に {"error":…} として届く。
        if (text.startsWith("{") && text.take(ERROR_PREFIX_CHARS).contains("\"error\"")) {
            val root = runCatching { Json.parseToJsonElement(text) }.getOrNull()
            val failure = failureOf(root, status = 0)
            if (failure.status != 0 || failure.reason != null) throw failure.toChatException()
        }
        return try {
            ChatApiCodec.decodePage(text, clock.epochMs())
        } catch (e: SerializationException) {
            throw ChatSourceException(ChatSourceError.TRANSIENT, cause = e)
        }
    }

    private fun ApiFailure.toChatException(): ChatSourceException {
        val error = when (reason) {
            "liveChatEnded" -> ChatSourceError.CHAT_ENDED
            "pageTokenInvalid", "invalidPageToken" -> ChatSourceError.PAGE_TOKEN_INVALID
            "liveChatDisabled", "liveChatNotFound" -> ChatSourceError.FORBIDDEN
            else -> when (toLiveApiError()) {
                LiveApiError.TRANSIENT -> ChatSourceError.TRANSIENT
                LiveApiError.UNAUTHORIZED -> ChatSourceError.UNAUTHORIZED
                LiveApiError.RATE_LIMITED -> ChatSourceError.RATE_LIMITED
                LiveApiError.QUOTA_EXCEEDED -> ChatSourceError.QUOTA_EXCEEDED
                LiveApiError.FORBIDDEN, LiveApiError.LIVE_NOT_ENABLED, LiveApiError.INVALID_TRANSITION -> ChatSourceError.FORBIDDEN
                // 理由の無い 404・405・501 は、コメントではなく口そのものが無い。
                LiveApiError.NOT_FOUND, LiveApiError.INVALID_REQUEST ->
                    if (kind == ChatSource.Kind.STREAM) ChatSourceError.UNSUPPORTED else ChatSourceError.FORBIDDEN
            }
        }
        return ChatSourceException(error, retryAfterMs, message = reason?.let { "$error: $it" })
    }

    companion object {
        /** API の上限。1回5単位は件数によらないので、いつも最大で頼む。 */
        const val PAGE_SIZE = 2_000

        private const val STREAM_SILENCE_MS = 15_000L

        /** サーバー側の期限は30秒。 */
        private const val STREAM_TOTAL_MS = 40_000L
        private const val POLL_SILENCE_MS = 10_000L
        private const val POLL_TOTAL_MS = 20_000L
        private const val ERROR_PREFIX_CHARS = 32
    }
}
