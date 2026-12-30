package app.livecaster.fakeyt

import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatConnection
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.chat.ChatSource
import app.livecaster.core.chat.DefaultChatHub
import app.livecaster.core.chat.QuotaPacer
import app.livecaster.core.chat.YouTubeChatSource
import app.livecaster.core.testdata.ChatApiCase
import app.livecaster.core.youtube.ApiCredential
import app.livecaster.core.youtube.DailyQuotaLedger
import app.livecaster.core.youtube.GoogleTokenEndpoint
import app.livecaster.core.youtube.HttpRequest
import app.livecaster.core.youtube.HttpResponse
import app.livecaster.core.youtube.HttpTransport
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.OAuthGrant
import app.livecaster.core.youtube.OAuthSession
import app.livecaster.core.youtube.OkHttpTransport
import app.livecaster.core.youtube.Secret
import app.livecaster.core.youtube.YouTubeLiveApi
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 擬似 YouTube → HTTP → 読み取り → 窓口 → 受け手、を通しで確かめる。 */
class ChatEndToEndTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val fakes = ArrayList<LocalFakeYouTube>()

    @After
    fun stop() {
        scope.cancel()
        fakes.forEach { it.close() }
    }

    private inner class Rig(
        options: FakeOptions = FakeOptions(streamSeconds = 1, pushIntervalMs = 10, pollingIntervalMs = 200),
        loggedIn: Boolean = true,
        private val transport: HttpTransport = OkHttpTransport(),
    ) {
        val fake = LocalFakeYouTube(options).also {
            it.start()
            fakes += it
        }
        val chat = fake.addLiveBroadcast("abcdefghijk", "見本")
        val quota = DailyQuotaLedger(SystemClock, MemoryQuotaStore())
        val session = OAuthSession(
            GoogleTokenEndpoint(transport, "client", SystemClock, fake.baseUrl),
            MemoryGrantStore(OAuthGrant(Secret(fake.validAccessToken), refreshToken = Secret(fake.validRefreshToken))),
            SystemClock,
        )
        val credential = if (loggedIn) ApiCredential.User(session) else ApiCredential.Key(Secret(fake.validApiKey))
        val api = YouTubeLiveApi(transport, session, quota, SystemClock, fake.baseUrl)

        private fun source(kind: ChatSource.Kind) = YouTubeChatSource(kind, transport, credential, SystemClock, fake.baseUrl)

        // 試験では1秒で閉じるので、割り当ての間隔は空けない。
        val hub = DefaultChatHub(
            scope, SystemClock, quota, source(ChatSource.Kind.STREAM), source(ChatSource.Kind.POLL),
            pacer = QuotaPacer(horizonMs = 1),
        )
        val got = CopyOnWriteArrayList<ChatEvent>()

        init {
            scope.launch { hub.batches("recorder").collect { got += it.events } }
        }

        suspend fun awaitConnection(want: ChatConnection) = eventually("$want にならない") { hub.state.value.connection == want }

        fun ids() = got.map { it.id }
    }

    @Test
    fun 全部の種類が_欄を落とさずに届く() = runBlocking {
        val rig = Rig(loggedIn = false)
        val events = ChatApiCase.all().flatMap { it.expect.events }
        rig.hub.start(rig.chat)
        rig.awaitConnection(ChatConnection.LIVE)
        rig.fake.post(rig.chat, events)
        eventually("全部届く") { rig.got.size >= events.size }

        // 擬似サーバーは、画像の URL を書かなければ仮のものを入れる。それ以外は元のまま。
        assertEquals(events.map { it.dedupeKey }, rig.got.map { it.dedupeKey })
        assertEquals(events.filter { it !is ChatEvent.Notice }, rig.got.filter { it !is ChatEvent.Notice })
    }

    @Test
    fun 閉じても切られても_1件も落とさず重ねない() = runBlocking {
        val rig = Rig(FakeOptions(streamSeconds = 1, pushIntervalMs = 10, redeliverOnReopen = 40))
        rig.hub.start(rig.chat)
        rig.awaitConnection(ChatConnection.LIVE)
        val expected = ArrayList<String>()
        repeat(60) { round ->
            val batch = List(10) { text("m-$round-$it") }
            expected += batch.map { it.id }
            rig.fake.post(rig.chat, batch)
            if (round % 15 == 7) rig.fake.dropConnections()
            delay(100)
        }
        eventually("全部届く", 30_000) { rig.got.size >= expected.size }
        delay(300)
        assertEquals(expected, rig.ids())
        assertTrue(rig.hub.state.value.duplicates >= 40)
        assertEquals(600, rig.hub.state.value.received)
    }

    @Test
    fun 続く5xxではlistに替え_遅い応答でも続ける() = runBlocking {
        val rig = Rig()
        rig.fake.failNext(Fault.SERVER_ERROR, times = 3, pathContains = "stream")
        rig.fake.delayNext(1_500, pathContains = "messages")
        rig.fake.post(rig.chat, listOf(text("1")))
        rig.hub.start(rig.chat)
        eventually("list で届く", 20_000) { rig.ids() == listOf("1") }
        assertEquals(ChatSource.Kind.POLL, rig.hub.state.value.sourceKind)
        rig.fake.post(rig.chat, listOf(text("2")))
        eventually("続きも届く") { rig.ids() == listOf("1", "2") }
        assertEquals(ChatConnection.LIVE, rig.hub.state.value.connection)
    }

    @Test
    fun 使い切り_認可切れ_終了_位置の無効を_それぞれの状態にする() = runBlocking {
        val quota = Rig()
        quota.fake.failNext(Fault.QUOTA_EXCEEDED)
        quota.hub.start(quota.chat)
        quota.awaitConnection(ChatConnection.QUOTA_EXHAUSTED)
        assertEquals(0, quota.quota.remaining())

        val auth = Rig()
        auth.fake.post(auth.chat, listOf(text("1")))
        auth.fake.expireAccessToken()
        auth.hub.start(auth.chat)
        eventually("取り直して読める") { auth.ids() == listOf("1") }
        auth.session.signOut()
        auth.awaitConnection(ChatConnection.AUTH_REQUIRED)

        val token = Rig()
        token.fake.post(token.chat, listOf(text("1")))
        token.hub.start(token.chat)
        eventually("届く") { token.ids() == listOf("1") }
        token.fake.failNext(Fault.PAGE_TOKEN_INVALID)
        delay(1_500)
        token.fake.post(token.chat, listOf(text("2")))
        eventually("先頭から開き直しても重ならない") { token.ids() == listOf("1", "2") }
        assertTrue(token.hub.state.value.duplicates >= 1)

        token.api.complete("abcdefghijk")
        token.awaitConnection(ChatConnection.ENDED)
    }

    @Test
    fun 送信_非表示_追放_解除() = runBlocking {
        val rig = Rig()
        rig.hub.start(rig.chat)
        rig.awaitConnection(ChatConnection.LIVE)
        rig.api.sendChat(rig.chat, "配信者から \"こんにちは\"")
        eventually("自分のコメントが届く") { rig.got.any { it is ChatEvent.Text && it.text == "配信者から \"こんにちは\"" && it.author.isOwner } }

        rig.fake.post(rig.chat, listOf(text("x1", "x"), text("x2", "x"), text("y1", "y"), text("y2", "y")))
        eventually("表示される") { rig.hub.display.value.events.size == 5 }
        assertTrue(rig.hub.pin("y1"))
        rig.api.deleteChat("y1")
        eventually("手元で消さなくても、YouTube からの知らせで固定が外れる") { rig.hub.pinned.value == null }
        assertEquals("liveChatMessageNotFound", assertFailsWith<LiveApiException> { rig.api.deleteChat("無い") }.reason)

        val ban = rig.api.ban(rig.chat, "UC-x", durationSec = 60)
        rig.hub.removeAuthorLocally("UC-x")
        eventually("消える") { rig.hub.display.value.events.map { it.id }.drop(1) == listOf("y2") }
        eventually("YouTube からの知らせも届く") { rig.got.any { it is ChatEvent.UserBanned && it.durationSec == 60L } }
        rig.api.unban(ban)
        assertEquals(LiveApiError.INVALID_REQUEST, assertFailsWith<LiveApiException> { rig.api.unban(ban) }.error)
        rig.fake.post(rig.chat, listOf(text("x3", "x")))
        eventually("解除した人のコメントがまた見える") { "x3" in rig.hub.display.value.events.map { it.id } }
        assertNull(rig.hub.pinned.value)
    }

    @Test
    fun 受け手が何人いても_YouTubeへの要求は1本() = runBlocking {
        val opens = AtomicInteger()
        val counting = object : HttpTransport {
            val real = OkHttpTransport()

            override suspend fun <T> execute(request: HttpRequest, handle: suspend (HttpResponse) -> T): T {
                opens.incrementAndGet()
                return real.execute(request, handle)
            }
        }
        val rig = Rig(FakeOptions(streamSeconds = 5), transport = counting)
        val alerts = CopyOnWriteArrayList<ChatEvent>()
        scope.launch { rig.hub.batches("alert").collect { batch -> alerts += batch.events.filterIsInstance<ChatEvent.Support>() } }
        rig.hub.start(rig.chat)
        rig.hub.start(rig.chat)
        rig.awaitConnection(ChatConnection.LIVE)
        val chat = text("s").author
        rig.fake.post(rig.chat, listOf(ChatEvent.SuperChat("s", 1, chat, ChatAmount(1, "JPY", "¥1"), 1), text("t")))
        eventually("両方に届く") { alerts.size == 1 && rig.got.size == 2 }
        assertEquals(1, opens.get())
        assertEquals(rig.fake.unitsUsed, rig.quota.dailyLimit - rig.quota.remaining())
    }

    @Test
    fun 止めたら_開いている接続をすぐ閉じる() = runBlocking {
        val rig = Rig(FakeOptions(streamSeconds = 30))
        rig.hub.start(rig.chat)
        rig.awaitConnection(ChatConnection.LIVE)
        rig.hub.stop()
        rig.fake.post(rig.chat, listOf(text("後")))
        delay(300)
        assertEquals(emptyList(), rig.ids())
        rig.hub.start(rig.chat)
        eventually("続きから届く") { rig.ids() == listOf("後") }
    }
}
