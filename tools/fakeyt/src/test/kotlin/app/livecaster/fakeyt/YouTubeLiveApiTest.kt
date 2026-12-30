package app.livecaster.fakeyt

import app.livecaster.core.youtube.ApiCredential
import app.livecaster.core.youtube.ApiMethod
import app.livecaster.core.youtube.AuthState
import app.livecaster.core.youtube.BroadcastStatus
import app.livecaster.core.youtube.DailyQuotaLedger
import app.livecaster.core.youtube.GoogleTokenEndpoint
import app.livecaster.core.youtube.HttpMethod
import app.livecaster.core.youtube.HttpRequest
import app.livecaster.core.youtube.HttpResponse
import app.livecaster.core.youtube.HttpTransport
import app.livecaster.core.youtube.IngestHealth
import app.livecaster.core.youtube.IngestStatus
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.NewBroadcast
import app.livecaster.core.youtube.OAuthGrant
import app.livecaster.core.youtube.OAuthSession
import app.livecaster.core.youtube.OkHttpTransport
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.PublicLiveLookup
import app.livecaster.core.youtube.Secret
import app.livecaster.core.youtube.YouTubeLiveApi
import app.livecaster.core.youtube.bodyText
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
import org.junit.After
import org.junit.Before
import org.junit.Test
import java.time.Instant
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 配信枠の操作を、擬似 YouTube に本物の HTTP で送って確かめる。 */
class YouTubeLiveApiTest {
    private val fake = LocalFakeYouTube()
    private val sent = ArrayList<HttpRequest>()

    /** 送った要求を控える。 */
    private val transport = object : HttpTransport {
        val real = OkHttpTransport()

        override suspend fun <T> execute(request: HttpRequest, handle: suspend (HttpResponse) -> T): T {
            sent += request
            return real.execute(request, handle)
        }
    }
    private val quota = DailyQuotaLedger(SystemClock, MemoryQuotaStore())
    private lateinit var session: OAuthSession
    private lateinit var api: YouTubeLiveApi

    @Before
    fun start() {
        fake.start()
        session = OAuthSession(
            GoogleTokenEndpoint(transport, "client", SystemClock, fake.baseUrl),
            MemoryGrantStore(OAuthGrant(Secret(fake.validAccessToken), refreshToken = Secret(fake.validRefreshToken))),
            SystemClock,
        )
        api = YouTubeLiveApi(transport, session, quota, SystemClock, fake.baseUrl)
    }

    @After
    fun stop() = fake.close()

    private fun failure(block: suspend () -> Unit): LiveApiException = assertFailsWith { runBlocking { block() } }

    private fun paths() = sent.map { "${it.method} ${it.url.substringAfter("/v3/").substringBefore('?')}" }

    private val request = NewBroadcast("見本の配信 & テスト", Privacy.UNLISTED, madeForKids = false, description = "説明")

    @Test
    fun 枠を作って_入口を結び_映像が届いたら始まり_終える() = runBlocking {
        assertEquals("見本の配信者", api.myChannel().title)
        val created = api.createBroadcast(request)
        assertEquals(request.title, created.title)
        assertEquals(Privacy.UNLISTED, created.privacy)
        assertFalse(created.autoStop)
        assertEquals(listOf(created.id), api.upcomingBroadcasts().map { it.id })

        val stream = api.reusableStream()
        assertTrue(stream.rtmpsUrl.startsWith("rtmps://"))
        assertEquals(IngestStatus.READY, stream.status)
        assertEquals(stream.id, api.bind(created.id, stream.id).boundStreamId)

        val early = failure { api.goLive(created.id) }
        assertEquals(LiveApiError.INVALID_TRANSITION, early.error)
        assertEquals("errorStreamInactive", early.reason)

        fake.setIngest(stream.id, IngestStatus.ACTIVE, IngestHealth.OK)
        assertEquals(IngestHealth.OK, api.stream(stream.id).health)
        // 自動開始で、もう始まっている。
        val live = api.goLive(created.id)
        assertEquals(BroadcastStatus.LIVE, live.status)
        assertTrue(live.actualStartMs != null && live.liveChatId != null)
        assertEquals(10_000, api.concurrentViewers(created.id))
        assertEquals(listOf(created.id), api.activeBroadcasts().map { it.id })

        assertEquals(BroadcastStatus.COMPLETE, api.complete(created.id).status)
        assertEquals(BroadcastStatus.COMPLETE, api.complete(created.id).status, "2回押しても失敗にしない")
        assertNull(api.concurrentViewers(created.id))
        assertEquals(LiveApiError.INVALID_TRANSITION, failure { api.goLive(created.id) }.error)
        assertEquals(fake.unitsUsed, quota.dailyLimit - quota.remaining(), "帳簿と、サーバーが数えた単位が合う")
    }

    @Test
    fun 別の端末から続きを始める_同じ入口と同じ鍵になる() = runBlocking {
        val created = api.createBroadcast(request)
        val stream = api.reusableStream()
        api.bind(created.id, stream.id)
        fake.setIngest(stream.id, IngestStatus.ACTIVE)
        fake.setIngest(stream.id, IngestStatus.INACTIVE)

        val other = YouTubeLiveApi(OkHttpTransport(), session, DailyQuotaLedger(SystemClock, MemoryQuotaStore()), SystemClock, fake.baseUrl)
        val resumed = other.activeBroadcasts().single()
        assertEquals(created.watchUrl, resumed.watchUrl)
        assertEquals(stream.streamKey, other.stream(checkNotNull(resumed.boundStreamId)).streamKey)
        assertEquals(stream.id, other.reusableStream().id)
    }

    @Test
    fun ほかで作った枠の自動終了を切ってから続ける_途切れても終わらない() = runBlocking {
        val stream = api.reusableStream()
        val id = insertRaw(autoStop = true, monitor = false)
        api.bind(id, stream.id)
        fake.setIngest(stream.id, IngestStatus.ACTIVE)
        api.goLive(id)
        assertTrue(api.broadcast(id).autoStop)
        assertFalse(api.disableAutoStop(id).autoStop)
        val before = sent.size
        assertFalse(api.disableAutoStop(id).autoStop)
        assertEquals(1, sent.size - before, "もう切れていれば読むだけ")
        fake.setIngest(stream.id, IngestStatus.INACTIVE)
        assertEquals(BroadcastStatus.LIVE, api.broadcast(id).status)
    }

    @Test
    fun テストを挟む設定の枠も_始められる() = runBlocking {
        val stream = api.reusableStream()
        val id = insertRaw(autoStop = false, monitor = true)
        api.bind(id, stream.id)
        fake.setIngest(stream.id, IngestStatus.ACTIVE)
        assertEquals(BroadcastStatus.LIVE, api.goLive(id).status)
        assertEquals(2, paths().count { it == "POST liveBroadcasts/transition" })
    }

    /** Studio など、このアプリ以外が作った枠。 */
    private suspend fun insertRaw(autoStop: Boolean, monitor: Boolean): String {
        val body = buildJsonObject {
            putJsonObject("snippet") {
                put("title", "ほかで作った枠")
                put("scheduledStartTime", Instant.now().plusSeconds(60).toString())
            }
            putJsonObject("status") { put("privacyStatus", "private") }
            putJsonObject("contentDetails") {
                put("enableAutoStop", autoStop)
                putJsonObject("monitorStream") { put("enableMonitorStream", monitor) }
            }
        }
        val raw = HttpRequest(
            HttpMethod.POST, "${fake.baseUrl}/youtube/v3/liveBroadcasts?part=id,snippet,status,contentDetails",
            mapOf("Authorization" to "Bearer ${fake.validAccessToken}"), body.toString(),
        )
        val reply = OkHttpTransport().execute(raw) { it.bodyText() }
        return Json.parseToJsonElement(reply).jsonObject.getValue("id").toString().trim('"')
    }

    @Test
    fun 題と公開範囲は_頼んだ方だけを直し_ほかの欄を消さない() = runBlocking {
        val created = api.createBroadcast(request)
        val renamed = api.updateBroadcast(created.id, title = "新しい題")
        assertEquals("新しい題", renamed.title)
        assertEquals(created.copy(title = "新しい題"), renamed)
        val put = Json.parseToJsonElement(checkNotNull(sent.last().body)).jsonObject
        assertEquals(setOf("id", "snippet"), put.keys)
        assertEquals("\"説明\"", put.getValue("snippet").jsonObject["description"].toString())
        assertEquals(Privacy.PUBLIC, api.updateBroadcast(created.id, privacy = Privacy.PUBLIC).privacy)
        assertEquals("新しい題", api.broadcast(created.id).title)
    }

    @Test
    fun 応答だけが失われても_枠と入口を二重に作らず_終了も成功になる() = runBlocking {
        fake.failNext(Fault.LOST_REPLY, pathContains = "liveBroadcasts")
        val created = api.createBroadcast(request)
        assertEquals(1, api.upcomingBroadcasts().size)
        assertEquals(1, paths().count { it == "POST liveBroadcasts" })

        // 入口は、読む → 作る（ここで応答が失われる） → 読み直す。
        api.reusableStream().let { stream ->
            api.bind(created.id, stream.id)
            fake.setIngest(stream.id, IngestStatus.ACTIVE)
        }
        fake.failNext(Fault.LOST_REPLY, pathContains = "transition")
        assertEquals(BroadcastStatus.COMPLETE, api.complete(created.id).status)
        assertEquals(1, paths().count { it == "POST liveBroadcasts/transition" })
    }

    @Test
    fun 読む要求は一時的な失敗をやり直し_書く要求は送り直さない() = runBlocking {
        val id = api.createBroadcast(request).id
        fake.failNext(Fault.SERVER_ERROR, times = 2)
        assertEquals(id, api.broadcast(id).id)
        fake.failNext(Fault.SERVER_ERROR, times = 3)
        assertEquals(LiveApiError.TRANSIENT, failure { api.broadcast(id) }.error)
        sent.clear()
        fake.failNext(Fault.SERVER_ERROR)
        assertEquals(LiveApiError.TRANSIENT, failure { api.sendChat("chat-$id", "やあ") }.error)
        assertEquals(1, sent.size)
    }

    @Test
    fun 認可が切れたら1回だけ取り直してやり直す() = runBlocking {
        fake.expireAccessToken()
        assertEquals("見本の配信者", api.myChannel().title)
        assertEquals(listOf(HttpMethod.GET, HttpMethod.POST, HttpMethod.GET), sent.map { it.method })
        fake.failNext(Fault.UNAUTHORIZED, times = 2, pathContains = "channels")
        assertEquals(LiveApiError.UNAUTHORIZED, failure { api.myChannel() }.error)
        session.signOut()
        assertEquals(AuthState.SIGNED_OUT, session.state.value)
        assertEquals(LiveApiError.UNAUTHORIZED, failure { api.myChannel() }.error)
    }

    @Test
    fun 失敗は理由の名前まで伝え_使い切りは帳簿にも付ける() = runBlocking {
        assertEquals("liveBroadcastNotFound", failure { api.broadcast("none") }.reason)
        fake.failNext(Fault.RATE_LIMITED)
        assertEquals(LiveApiError.RATE_LIMITED, failure { api.myChannel() }.error)
        fake.failNext(Fault.QUOTA_EXCEEDED)
        assertEquals(LiveApiError.QUOTA_EXCEEDED, failure { api.myChannel() }.error)
        assertEquals(0, quota.remaining())
        assertEquals("見本の配信者", api.myChannel().title, "帳簿が0でも、配信の操作は止めない")
    }

    @Test
    fun 認可と鍵を_URLにも例外の文にも出さない() = runBlocking {
        val stream = api.reusableStream()
        fake.failNext(Fault.FORBIDDEN)
        val shown = failure { api.myChannel() }.stackTraceToString() + sent.joinToString { it.toString() + it.url } + stream
        for (secret in listOf(fake.validAccessToken, fake.validRefreshToken, stream.streamKey.value)) assertFalse(secret in shown)
    }

    @Test
    fun つながらないときは一時的な失敗にする() = runBlocking {
        fake.close()
        assertEquals(LiveApiError.TRANSIENT, failure { api.sendChat("c", "x") }.error)
    }

    @Test
    fun ログインなしで_URLからコメント欄を見つける() = runBlocking {
        val key = ApiCredential.Key(Secret(fake.validApiKey), mapOf("X-Android-Package" to "app.livecaster"))
        val lookup = PublicLiveLookup(transport, key, quota, fake.baseUrl)
        val chat = fake.addLiveBroadcast("abcdefghijk", "公開の配信")
        val found = lookup.find("https://www.youtube.com/live/abcdefghijk?si=x")
        assertEquals(chat, found.liveChatId)
        assertEquals("公開の配信", found.title)
        assertEquals(10_000, found.concurrentViewers)
        assertEquals("app.livecaster", sent.last().headers["X-Android-Package"])
        assertFalse(fake.validApiKey in sent.last().url)
        assertEquals("videoNotFound", failure { lookup.find("zzzzzzzzzzz") }.reason)
        val before = sent.size
        assertEquals(LiveApiError.INVALID_REQUEST, failure { lookup.find("https://example.com/") }.error)
        assertEquals(before, sent.size)
        val wrong = PublicLiveLookup(transport, ApiCredential.Key(Secret("wrong")), quota, fake.baseUrl)
        assertEquals(LiveApiError.UNAUTHORIZED, failure { wrong.find("abcdefghijk") }.error)
        assertEquals(quota.dailyLimit - quota.remaining(), sent.size * ApiMethod.VIDEOS_LIST.units)
    }
}
