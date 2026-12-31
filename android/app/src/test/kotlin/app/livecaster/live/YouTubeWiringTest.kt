package app.livecaster.live

import android.content.Context
import androidx.datastore.core.DataStoreFactory
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.FakeDevice
import app.livecaster.FakeForeground
import app.livecaster.TestApp
import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.youtube.AuthSession
import app.livecaster.core.youtube.AuthState
import app.livecaster.core.youtube.BroadcastSetup
import app.livecaster.core.youtube.BroadcastStatus
import app.livecaster.core.youtube.IngestStatus
import app.livecaster.core.youtube.Latency
import app.livecaster.core.youtube.LiveApi
import app.livecaster.core.youtube.NewBroadcast
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.Secret
import app.livecaster.data.LocalData
import app.livecaster.fake.FakeEngine
import app.livecaster.fake.FakePublisher
import app.livecaster.fakeyt.FakeOptions
import app.livecaster.fakeyt.LocalFakeYouTube
import app.livecaster.media.LiveEngine
import app.livecaster.remote.RemoteConfig
import app.livecaster.scene.SceneRepository
import app.livecaster.store.AppSettings
import app.livecaster.store.AppSettingsSerializer
import app.livecaster.store.AssetStore
import app.livecaster.store.SecretKeySource
import app.livecaster.store.StreamKeyStore
import app.livecaster.stream.StreamPublisher
import java.io.ByteArrayOutputStream
import java.io.File
import javax.crypto.KeyGenerator
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith

/** 配信の進行を、本物の API・コメント・記録・調整の部品につないで、擬似 YouTube を相手に通す。映像と送信だけ仮。 */
@RunWith(AndroidJUnit4::class)
class YouTubeWiringTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val data by lazy { LocalData(ApplicationProvider.getApplicationContext(), folder.root, File(folder.root, "recordings"), TestApp.KEY) }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default.limitedParallelism(1))
    private val youtube = LocalFakeYouTube(FakeOptions(pushIntervalMs = 10)).also { it.start() }

    private val auth = object : AuthSession {
        override val state = MutableStateFlow(AuthState.SIGNED_IN)

        override suspend fun accessToken() = Secret(youtube.validAccessToken)

        override fun invalidate(token: Secret) = Unit

        override suspend fun signOut() = Unit
    }

    @After
    fun stop() {
        scope.cancel()
        youtube.close()
    }

    @Test
    fun aBroadcastGoesOutIsReadAndEnds() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val real = DefaultLiveParts(context, auth, AssetStore(context, folder.newFolder("assets"), data.studio), data.studio, folder.newFolder("data"), youtubeOrigin = youtube.baseUrl)
        val parts = object : LiveParts by real {
            override val engine: LiveEngine = FakeEngine(real.clock, scope)
            override fun newPublisher(delayMs: Long): StreamPublisher = FakePublisher(clock)
        }
        val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        val settings = DataStoreFactory.create(AppSettingsSerializer, scope = scope) { File(folder.root, "settings.json") }
        val controller = LiveController(
            parts = parts,
            device = FakeDevice(),
            settingsStore = settings,
            scenes = SceneRepository(parts.sceneStore).also { it.load() },
            keys = StreamKeyStore(File(folder.root, "key"), SecretKeySource { key }),
            history = data.history,
            broadcasts = MadeBroadcasts(folder.root, parts.liveApi, parts.studio, scope, System::currentTimeMillis),
            fetchedRemote = MutableStateFlow(RemoteConfig()),
            foreground = FakeForeground(),
            recordingDirectory = folder.newFolder("recordings"),
            scope = scope,
        )

        controller.start(StartRequest.NewBroadcast("川沿いを歩く", Privacy.UNLISTED, madeForKids = false))
        val live = controller.await { it.stage == Stage.LIVE && it.broadcast?.liveChatId != null }
        val api: LiveApi = assertNotNull(real.liveApi)
        val broadcast = assertNotNull(live.broadcast)
        val chat = assertNotNull(broadcast.liveChatId)
        youtube.setIngest(assertNotNull(broadcast.boundStreamId), IngestStatus.ACTIVE)
        controller.await { it.broadcast?.status == BroadcastStatus.LIVE }

        youtube.post(
            chat,
            listOf(
                ChatEvent.Text("t1", System.currentTimeMillis(), ChatAuthor("UC1", "視聴者A"), "おはようございます"),
                ChatEvent.SuperChat("s1", System.currentTimeMillis(), ChatAuthor("UC2", "視聴者B"), ChatAmount(500_000_000, "JPY", "￥500"), text = "", tier = 2),
            ),
        )
        val hub = assertNotNull(real.chat)
        withTimeout(WAIT_MS) { hub.display.first { d -> d.events.map { it.id }.containsAll(listOf("t1", "s1")) } }
        assertTrue(hub.pin("t1"))

        controller.end(completeBroadcast = true)
        controller.await { it.stage == Stage.PREPARING && it.finishedRecapId != null }
        assertEquals(BroadcastStatus.COMPLETE, api.broadcast(broadcast.id).status)
        val recap = data.history.recaps.value.single()
        assertNull(recap.leftOpenBroadcastId)
        // 記録は、本物のファイルから読み直せて書き出せる。
        assertNotNull(parts.sessionLogs.summary(recap.id))
        val exported = ByteArrayOutputStream().also { parts.sessionLogs.export(recap.id, it) }.toString()
        assertTrue(recap.id in exported)
        assertTrue(youtube.validAccessToken !in exported)
        // 数秒の配信は、次の初期値の材料にしない。
        assertEquals(0, parts.profileStore.load().outcomes.size)
        assertEquals(AppSettings().quality, settings.data.first().quality)
    }

    /** 予約 → 枠の設定 → 広告 → 管理者 → 履歴を、アプリの組み立てのまま擬似 YouTube に通す（F-31〜F-34）。 */
    @Test
    fun theStudioPartsReachYouTube(): Unit = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val real = DefaultLiveParts(context, auth, AssetStore(context, folder.newFolder("assets"), data.studio), data.studio, folder.newFolder("data"), youtubeOrigin = youtube.baseUrl)
        val api = assertNotNull(real.liveApi)
        val studio = assertNotNull(real.studio)
        assertNull(real.publicChat)
        val category = studio.categories("JP", "ja").first()
        val image = folder.newFile("thumbnail.jpg").apply { writeBytes(byteArrayOf(-1, -40, -1, -32) + ByteArray(100)) }
        val broadcasts = MadeBroadcasts(folder.newFolder("made"), api, studio, scope, System::currentTimeMillis)
        val made = broadcasts.plan(
            BroadcastSetups(studio),
            NewBroadcast("夜の配信", Privacy.UNLISTED, madeForKids = false, scheduledStartMs = System.currentTimeMillis() + 3_600_000),
            BroadcastSetup("夜の街を歩きます", category.id, Latency.LOW, dvr = false),
            image,
        )
        assertEquals(emptySet(), made.problems)
        val id = made.broadcast.id
        assertEquals(listOf(id), api.upcomingBroadcasts().map { it.id })
        assertEquals(104, youtube.thumbnailOf(id)?.size)
        assertTrue("夜の街を歩きます" in youtube.broadcastJson(id).toString())
        // 収益化していないチャンネル。
        assertNull(studio.ads(id))

        val chat = assertNotNull(made.broadcast.liveChatId)
        val added = studio.addModerator(chat, "UC-helper")
        assertEquals(listOf("UC-helper"), studio.moderators(chat).map { it.channelId })
        studio.removeModerator(added.id)
        assertEquals(emptyList(), youtube.moderatorChannels())

        studio.deleteBroadcast(id)
        assertEquals(emptyList(), api.upcomingBroadcasts())

        // 作っただけでやめた枠は、チャンネルに残らない。
        val unused = broadcasts.create(NewBroadcast("やめた配信", Privacy.UNLISTED, madeForKids = false))
        assertEquals(listOf(unused.id), api.upcomingBroadcasts().map { it.id })
        broadcasts.discard(unused.id)
        withTimeout(WAIT_MS) { while (api.upcomingBroadcasts().isNotEmpty()) delay(50) }
    }

    /** ログインの設定が無く、API キーだけを渡した版（F-35）。 */
    @Test
    fun aKeyOnlyBuildReadsAPublicChat(): Unit = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        youtube.addLiveBroadcast("public-0001", "だれかの配信")
        val real = DefaultLiveParts(context, null, AssetStore(context, folder.newFolder("assets"), data.studio), data.studio, folder.newFolder("data"), youtube.baseUrl, apiKey = youtube.validApiKey)
        assertNull(real.liveApi)
        assertNull(real.studio)
        val public = assertNotNull(real.publicChat)
        val hub = assertNotNull(real.chat)
        val found = public.find("https://www.youtube.com/live/public-0001")
        assertEquals("だれかの配信", found.title)
        val chat = assertNotNull(found.liveChatId)
        public.use(true)
        hub.start(chat)
        youtube.post(chat, listOf(ChatEvent.Text("t1", System.currentTimeMillis(), ChatAuthor("UC1", "視聴者A"), "こんにちは")))
        withTimeout(WAIT_MS) { hub.display.first { d -> d.events.any { it.id == "t1" } } }
        hub.stop()
    }

    @Test
    fun aBuildWithoutLoginOrKeyHasNoChat() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val real = DefaultLiveParts(context, null, AssetStore(context, folder.newFolder("assets"), data.studio), data.studio, folder.newFolder("data"), youtube.baseUrl)
        assertNull(real.publicChat)
        assertNull(real.chat)
    }

    private suspend fun LiveController.await(ready: (LiveStatus) -> Boolean) = withTimeout(WAIT_MS) { status.first(ready) }

    private companion object {
        const val WAIT_MS = 30_000L
    }
}
