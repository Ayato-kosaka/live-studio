package app.livecaster.fakeyt

import app.livecaster.core.chat.ChatSource
import app.livecaster.core.chat.ChatSourceError
import app.livecaster.core.chat.ChatSourceException
import app.livecaster.core.chat.YouTubeChatSource
import app.livecaster.core.youtube.ApiCredential
import app.livecaster.core.youtube.HttpMethod
import app.livecaster.core.youtube.HttpRequest
import app.livecaster.core.youtube.OkHttpTransport
import app.livecaster.core.youtube.Secret
import app.livecaster.core.youtube.bodyText
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Test
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

/** 本物の接続で起きる、行儀の悪い相手。 */
class TransportTest {
    private val requests = AtomicInteger()
    private var servers = ArrayList<MiniHttpServer>()

    private fun serve(handler: (Exchange) -> Unit): String {
        val server = MiniHttpServer {
            requests.incrementAndGet()
            handler(it)
        }
        servers += server
        server.start(0)
        return "http://127.0.0.1:${server.port}"
    }

    @After
    fun stop() = servers.forEach { it.close() }

    private fun chatError(kind: ChatSource.Kind, handler: (Exchange) -> Unit): ChatSourceError {
        val source = YouTubeChatSource(kind, OkHttpTransport(), ApiCredential.Key(Secret("k")), SystemClock, serve(handler))
        return assertFailsWith<ChatSourceException> { runBlocking { source.open("chat", null).toList() } }.error
    }

    @Test
    fun 公衆WiFiのログイン画面を_コメントと取り違えない() {
        val html = "<html>ログインしてください</html>"
        assertEquals(ChatSourceError.TRANSIENT, chatError(ChatSource.Kind.STREAM) { it.respond(302, html, mapOf("Location" to "http://127.0.0.1:1/")) })
        assertEquals(ChatSourceError.UNSUPPORTED, chatError(ChatSource.Kind.STREAM) { it.respond(200, html) })
        assertEquals(ChatSourceError.TRANSIENT, chatError(ChatSource.Kind.POLL) { it.respond(200, html) })
        assertEquals(ChatSourceError.UNSUPPORTED, chatError(ChatSource.Kind.STREAM) { it.respond(404, html) })
    }

    @Test
    fun 応答の並びの途中に来た失敗と_途中で切れた応答() {
        assertEquals(
            ChatSourceError.QUOTA_EXCEEDED,
            chatError(ChatSource.Kind.STREAM) {
                it.beginChunks()
                it.chunk("""[{"nextPageToken":"a","items":[]},""")
                it.chunk(ApiJson.error(403, "quotaExceeded") + "]")
                it.endChunks()
            },
        )
        assertEquals(
            ChatSourceError.TRANSIENT,
            chatError(ChatSource.Kind.STREAM) {
                it.beginChunks()
                it.chunk("""[{"nextPageToken":"a",""")
                it.endChunks()
            },
        )
    }

    @Test
    fun 応答が無くても_取り消せばすぐ戻る() = runBlocking {
        val url = serve { Thread.sleep(20_000) }
        val from = System.nanoTime()
        assertFailsWith<TimeoutCancellationException> {
            withTimeout(300) { OkHttpTransport().execute(HttpRequest(HttpMethod.GET, url)) { it.bodyText() } }
        }
        assertTrue(System.nanoTime() - from < 3_000_000_000)
    }

    @Test
    fun 本文のある要求は_応答の前に切れても送り直さない() = runBlocking {
        val url = serve { it.abort() }
        assertFailsWith<IOException> {
            OkHttpTransport().execute(HttpRequest(HttpMethod.POST, url, body = "{}")) { it.bodyText() }
        }
        assertEquals(1, requests.get())
    }

    @Test
    fun 大きすぎる応答は読むのをやめる() {
        val url = serve { it.respond(200, "x".repeat(100_000)) }
        assertFailsWith<IOException> {
            runBlocking { OkHttpTransport().execute(HttpRequest(HttpMethod.GET, url)) { it.bodyText(maxBytes = 10_000) } }
        }
    }
}
