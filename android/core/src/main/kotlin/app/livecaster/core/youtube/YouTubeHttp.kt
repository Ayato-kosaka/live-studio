package app.livecaster.core.youtube

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.serialization.json.JsonObject
import java.io.IOException
import java.net.URLEncoder

/** 本番の接続先。試験では擬似 YouTube の URL に替える。 */
const val YOUTUBE_API_ORIGIN: String = "https://youtube.googleapis.com"

internal fun apiUrl(origin: String, path: String, query: List<Pair<String, String?>>, upload: Boolean = false): String =
    query.filter { it.second != null }.joinToString("&", prefix = "${origin.trimEnd('/')}${if (upload) "/upload" else ""}/youtube/v3/$path?") { (name, value) ->
        "$name=${URLEncoder.encode(value, Charsets.UTF_8.name())}"
    }

/** 配信枠などの、1回で終わる要求。割り当ての記録・401 のやり直し・失敗の言い換えを、ここにまとめる。 */
internal class YouTubeHttp(
    private val transport: HttpTransport,
    private val credential: ApiCredential,
    private val quota: QuotaLedger,
    private val origin: String,
) {
    /** 読むだけの要求。一時的な失敗は、間を空けて2回までやり直す。 */
    suspend fun get(method: ApiMethod, path: String, vararg query: Pair<String, String?>): JsonObject {
        for (waitMs in READ_RETRY_MS) {
            try {
                return send(method, HttpMethod.GET, apiUrl(origin, path, query.toList()))
            } catch (e: LiveApiException) {
                if (e.error != LiveApiError.TRANSIENT) throw e
            }
            delay(waitMs)
        }
        return send(method, HttpMethod.GET, apiUrl(origin, path, query.toList()))
    }

    /** 書く要求。結果が分からない失敗でも送り直さない。応答の本文が無ければ空のオブジェクト。 */
    suspend fun write(
        method: ApiMethod,
        http: HttpMethod,
        path: String,
        body: JsonObject?,
        vararg query: Pair<String, String?>,
    ): JsonObject = send(method, http, apiUrl(origin, path, query.toList()), body)

    /** 絵を送る。細い回線でも送り切れるように、長く待つ。 */
    suspend fun upload(
        method: ApiMethod,
        path: String,
        bytes: ByteArray,
        contentType: String,
        vararg query: Pair<String, String?>,
    ): JsonObject = send(
        method, HttpMethod.POST, apiUrl(origin, path, query.toList() + ("uploadType" to "media"), upload = true),
        bytes = bytes, contentType = contentType,
    )

    private suspend fun send(
        method: ApiMethod,
        http: HttpMethod,
        url: String,
        body: JsonObject? = null,
        bytes: ByteArray? = null,
        contentType: String? = null,
    ): JsonObject {
        var renewed = false
        while (true) {
            val authorization = credential.authorize()
            quota.record(method)
            val reply = try {
                transport.execute(request(http, url, authorization.headers, body, bytes, contentType)) { response ->
                    Triple(response.status, response.header("Retry-After"), response.bodyText())
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: IOException) {
                throw LiveApiException(LiveApiError.TRANSIENT, "network", cause = e)
            }
            val (status, retryAfter, text) = reply
            if (status in 200..299) return parse(text)

            val failure = parseFailure(status, text, retryAfter)
            when (failure.toLiveApiError()) {
                LiveApiError.UNAUTHORIZED -> {
                    authorization.rejected()
                    // API キーは取り直せないので、やり直しても同じ。
                    if (renewed || credential is ApiCredential.Key) throw failure.toException()
                    renewed = true
                }
                LiveApiError.QUOTA_EXCEEDED -> {
                    quota.markExhausted()
                    throw failure.toException()
                }
                else -> throw failure.toException()
            }
        }
    }

    private fun request(
        http: HttpMethod,
        url: String,
        headers: Map<String, String>,
        body: JsonObject?,
        bytes: ByteArray?,
        contentType: String?,
    ): HttpRequest =
        if (bytes == null || contentType == null) {
            HttpRequest(http, url, headers, body?.toString())
        } else {
            HttpRequest(
                http, url, headers, bytes = bytes, contentType = contentType,
                readTimeoutMs = UPLOAD_TIMEOUT_MS, totalTimeoutMs = UPLOAD_TIMEOUT_MS,
            )
        }

    private fun parse(text: String): JsonObject =
        if (text.isBlank()) JsonObject(emptyMap()) else parseJsonObject(text) ?: throw malformed()

    companion object {
        private const val UPLOAD_TIMEOUT_MS = 90_000L
        private val READ_RETRY_MS = longArrayOf(500, 1_500)

        /** 200 なのに読めない応答。書く要求なら、書けたかどうかが分からない。 */
        fun malformed() = LiveApiException(LiveApiError.TRANSIENT, "malformedResponse")
    }
}
