package app.livecaster.fakeyt

import app.livecaster.core.youtube.AdSchedule
import app.livecaster.core.youtube.AdStatus
import app.livecaster.core.youtube.ApiMethod
import app.livecaster.core.youtube.AuthSession
import app.livecaster.core.youtube.AuthState
import app.livecaster.core.youtube.BroadcastSetup
import app.livecaster.core.youtube.DailyQuotaLedger
import app.livecaster.core.youtube.IngestStatus
import app.livecaster.core.youtube.Latency
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.LiveStatistics
import app.livecaster.core.youtube.NewBroadcast
import app.livecaster.core.youtube.OkHttpTransport
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.Secret
import app.livecaster.core.youtube.ThumbnailImage
import app.livecaster.core.youtube.VideoCategory
import app.livecaster.core.youtube.YouTubeLiveApi
import app.livecaster.core.youtube.YouTubeStudioApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 枠の設定・広告・管理者・数を、擬似 YouTube に本物の HTTP で送って確かめる。 */
class YouTubeStudioApiTest {
    private var fake = LocalFakeYouTube().apply { start() }
    private val quota = DailyQuotaLedger(SystemClock, MemoryQuotaStore())
    private var live = liveApi()
    private var studio = studioApi()

    private class Session(private val fake: LocalFakeYouTube) : AuthSession {
        override val state = MutableStateFlow(AuthState.SIGNED_IN)
        override suspend fun accessToken() = Secret(fake.validAccessToken)
        override fun invalidate(token: Secret) = Unit
        override suspend fun signOut() = Unit
    }

    private fun liveApi() = YouTubeLiveApi(OkHttpTransport(), Session(fake), quota, SystemClock, fake.baseUrl)

    private fun studioApi() = YouTubeStudioApi(OkHttpTransport(), Session(fake), quota, fake.baseUrl)

    private fun monetized() {
        fake.close()
        fake = LocalFakeYouTube(FakeOptions(monetized = true)).apply { start() }
        live = liveApi()
        studio = studioApi()
    }

    @After
    fun close() = fake.close()

    private fun make(title: String = "題", startMs: Long? = null) = runBlocking {
        live.createBroadcast(NewBroadcast(title, Privacy.UNLISTED, madeForKids = false, scheduledStartMs = startMs))
    }

    private fun part(id: String, part: String) = checkNotNull(fake.broadcastJson(id)).getValue(part).jsonObject

    private fun value(id: String, part: String, name: String) = part(id, part)[name]?.jsonPrimitive?.content

    private fun goLive(id: String) = runBlocking {
        val stream = live.reusableStream()
        live.bind(id, stream.id)
        fake.setIngest(stream.id, IngestStatus.ACTIVE)
    }

    @Test
    fun 説明と分類を変えても_題と予定時刻と公開範囲は残る(): Unit = runBlocking {
        val start = System.currentTimeMillis() / 1_000 * 1_000 + 3_600_000
        val made = make("ならべて歩く", start)
        studio.applyDetails(made.id, "きょうの道のり\n2行目", "20")
        val after = live.broadcast(made.id)
        assertEquals("ならべて歩く" to start, after.title to after.scheduledStartMs)
        assertEquals(Privacy.UNLISTED, after.privacy)
        assertEquals("きょうの道のり\n2行目" to "20", value(made.id, "snippet", "description") to value(made.id, "snippet", "categoryId"))
        studio.applyDetails(made.id, "", null)
        assertEquals("" to "20", value(made.id, "snippet", "description") to value(made.id, "snippet", "categoryId"), "分類を選んでいなければ変えない")
    }

    @Test
    fun 遅延と巻き戻しは始める前に変えられ_自動開始は残る(): Unit = runBlocking {
        val made = make()
        studio.applyPlayback(made.id, Latency.ULTRA_LOW, dvr = false)
        assertEquals("ultraLow" to "false", value(made.id, "contentDetails", "latencyPreference") to value(made.id, "contentDetails", "enableDvr"))
        assertEquals("true" to "false", value(made.id, "contentDetails", "enableAutoStart") to value(made.id, "contentDetails", "enableAutoStop"))
        goLive(made.id)
        val failure = assertFailsWith<LiveApiException> { studio.applyPlayback(made.id, Latency.NORMAL, dvr = true) }
        assertEquals(LiveApiError.INVALID_TRANSITION, failure.error, "始まった後は変えられない")
    }

    @Test
    fun サムネイルは絵のまま届く(): Unit = runBlocking {
        val made = make()
        // 文字に直すと壊れる値を入れる。
        val bytes = ByteArray(300_000) { (it * 31).toByte() }
        studio.setThumbnail(made.id, ThumbnailImage(bytes))
        assertContentEquals(bytes, fake.thumbnailOf(made.id))
        assertFailsWith<IllegalArgumentException> { ThumbnailImage(ByteArray(ThumbnailImage.MAX_BYTES + 1)) }
        fake.failNext(Fault.FORBIDDEN)
        assertEquals(LiveApiError.FORBIDDEN, assertFailsWith<LiveApiException> { studio.setThumbnail(made.id, ThumbnailImage(bytes)) }.error)
    }

    @Test
    fun 分類は動画に付けられるものだけ(): Unit = runBlocking {
        assertEquals(listOf("20", "22", "24"), studio.categories("JP", "ja").map(VideoCategory::id))
    }

    @Test
    fun 予約を取り消せる_もう無くてもよい_始まった枠は消さない(): Unit = runBlocking {
        val made = make(startMs = System.currentTimeMillis() + 86_400_000)
        assertEquals(listOf(made.id), live.upcomingBroadcasts().map { it.id })
        studio.deleteBroadcast(made.id)
        assertTrue(live.upcomingBroadcasts().isEmpty())
        studio.deleteBroadcast(made.id)
        val started = make()
        goLive(started.id)
        assertEquals(LiveApiError.INVALID_TRANSITION, assertFailsWith<LiveApiException> { studio.deleteBroadcast(started.id) }.error)
    }

    @Test
    fun 収益化していなければ_広告は使えない(): Unit = runBlocking {
        val made = make()
        goLive(made.id)
        assertNull(studio.ads(made.id))
        assertEquals(LiveApiError.FORBIDDEN, assertFailsWith<LiveApiException> { studio.setAdSchedule(made.id, AdSchedule.Every(360)) }.error)
        fake.failNext(Fault.FORBIDDEN, pathContains = "liveBroadcasts")
        assertNull(studio.ads(made.id), "欄ごと断られても同じ")
    }

    @Test
    fun 広告をいま入れ_間隔を変えても_収益化は切らない(): Unit = runBlocking {
        monetized()
        val made = make()
        assertEquals(AdStatus(on = true, AdSchedule.Off), studio.ads(made.id))
        assertEquals(LiveApiError.INVALID_TRANSITION, assertFailsWith<LiveApiException> { studio.insertAd(made.id) }.error, "始まる前は入れられない")
        goLive(made.id)
        studio.insertAd(made.id)
        assertEquals(listOf(made.id), fake.adsInserted())

        assertEquals(AdStatus(on = true, AdSchedule.Every(720)), studio.setAdSchedule(made.id, AdSchedule.Every(1_000)), "6分きざみに切り下がる")
        assertEquals("on", value(made.id, "monetizationDetails", "adsMonetizationStatus"))
        assertEquals(AdStatus(on = true, AdSchedule.Off), studio.setAdSchedule(made.id, AdSchedule.Off))
        assertEquals("on", value(made.id, "monetizationDetails", "adsMonetizationStatus"), "自動を止めても、収益化は切らない")
        assertFailsWith<IllegalArgumentException> { studio.setAdSchedule(made.id, AdSchedule.ByYouTube) }
    }

    @Test
    fun 管理者を任命し_一覧で見て_解除できる(): Unit = runBlocking {
        val chat = fake.addLiveBroadcast("LIVE0000001", "題")
        val made = studio.addModerator(chat, "UC-helper")
        assertEquals(made, studio.addModerator(chat, "UC-helper"), "二度任命しても増えない")
        assertEquals(listOf("UC-helper"), studio.moderators(chat).map { it.channelId })
        studio.removeModerator(made.id)
        assertTrue(fake.moderatorChannels().isEmpty())
        val before = quota.remaining()
        studio.moderators(chat)
        assertEquals(50, before - quota.remaining())
    }

    @Test
    fun 視聴者数と高評価を1回で読む_隠していれば分からないとする(): Unit = runBlocking {
        fake.addLiveBroadcast("LIVE0000001", "題")
        fake.setStatistics("LIVE0000001", viewers = 321, likes = 45)
        val before = quota.remaining()
        assertEquals(LiveStatistics(321, 45), studio.statistics("LIVE0000001"))
        assertEquals(ApiMethod.VIDEOS_LIST.units, before - quota.remaining())
        fake.setStatistics("LIVE0000001", viewers = null, likes = null)
        assertEquals(LiveStatistics(null, null), studio.statistics("LIVE0000001"))
    }

    @Test
    fun 終えた配信を新しい順に返す(): Unit = runBlocking {
        val ids = List(2) { i ->
            make("題$i").id.also {
                goLive(it)
                live.complete(it)
                Thread.sleep(5)
            }
        }
        assertEquals(ids.reversed(), studio.pastBroadcasts().map { it.id })
    }

    @Test
    fun 説明は5000字まで() {
        assertFailsWith<IllegalArgumentException> { BroadcastSetup(description = "あ".repeat(5_001)) }
        assertTrue(BroadcastSetup(dvr = false).changesPlayback)
        assertTrue(!BroadcastSetup(description = "説明").changesPlayback)
    }
}
