package app.livecaster.core.youtube

import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asExecutor
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.MediaType
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.Response
import okio.BufferedSink
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** [HttpTransport] の本番の実装。アプリで1つだけ作って使い回す（接続を使い回すため）。 */
class OkHttpTransport(io: CoroutineDispatcher = Dispatchers.IO) : HttpTransport {
    private val client = OkHttpClient.Builder()
        .followRedirects(false)
        .connectTimeout(10, TimeUnit.SECONDS)
        .writeTimeout(15, TimeUnit.SECONDS)
        .build()
    private val executor = io.asExecutor()

    override suspend fun <T> execute(request: HttpRequest, handle: suspend (HttpResponse) -> T): T {
        val call = client.newBuilder()
            .readTimeout(request.readTimeoutMs, TimeUnit.MILLISECONDS)
            .callTimeout(request.totalTimeoutMs, TimeUnit.MILLISECONDS)
            .build()
            .newCall(request.toOkHttp())
        try {
            val response = call.await()
            return handle(OkHttpResponse(call, response))
        } finally {
            // 最後まで読んでいれば何も起きず、途中でやめたときは接続を切る。body を閉じるだけだと、残りを読み捨てようとして待たされる。
            call.cancel()
        }
    }

    private fun HttpRequest.toOkHttp(): Request {
        val payload = when (method) {
            HttpMethod.POST, HttpMethod.PUT -> OneShotBody(bytes ?: body.orEmpty().toByteArray(), contentType.toMediaType())
            HttpMethod.GET, HttpMethod.DELETE -> null
        }
        return Request.Builder()
            .url(url)
            .apply { headers.forEach { (name, value) -> header(name, value) } }
            .method(method.name, payload)
            .build()
    }

    /** 送り始めてから切れたときに、OkHttp が自動で送り直さないようにする。 */
    private class OneShotBody(private val bytes: ByteArray, private val type: MediaType) : RequestBody() {
        override fun contentType(): MediaType = type
        override fun contentLength(): Long = bytes.size.toLong()
        override fun isOneShot(): Boolean = true
        override fun writeTo(sink: BufferedSink) {
            sink.write(bytes)
        }
    }

    private suspend fun Call.await(): Response = suspendCancellableCoroutine { cont ->
        cont.invokeOnCancellation { cancel() }
        enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) = cont.resumeWithException(e)

            override fun onResponse(call: Call, response: Response) =
                cont.resume(response) { _, late, _ -> late.close() }
        })
    }

    private inner class OkHttpResponse(private val call: Call, private val response: Response) : HttpResponse {
        private val source = response.body.source()

        override val status: Int get() = response.code

        override fun header(name: String): String? = response.header(name)

        override suspend fun read(): ByteArray? = suspendCancellableCoroutine { cont ->
            cont.invokeOnCancellation { call.cancel() }
            executor.execute {
                val chunk = try {
                    // 1バイトでも届けば戻る。その時点で手元にある分だけを渡す。
                    if (source.request(1)) source.readByteArray(source.buffer.size) else null
                } catch (e: IOException) {
                    cont.resumeWithException(e)
                    return@execute
                } catch (e: IllegalStateException) {
                    // 取り消しと同時に閉じられたとき。
                    cont.resumeWithException(IOException(e))
                    return@execute
                }
                cont.resume(chunk)
            }
        }
    }
}
