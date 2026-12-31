package app.livecaster.live

import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.core.Clock
import app.livecaster.core.chat.ChatAmount
import app.livecaster.core.chat.ChatAuthor
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.chat.ChatHubState
import app.livecaster.core.metrics.MoneyTotal
import app.livecaster.core.youtube.BroadcastSetup
import app.livecaster.core.youtube.Latency
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.NewBroadcast
import app.livecaster.core.youtube.Privacy
import app.livecaster.core.youtube.PublicLive
import app.livecaster.core.youtube.Secret
import app.livecaster.data.HistoryStore
import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import org.junit.Test
import org.junit.runner.RunWith

/** 枠の設定・数・移り変わり・ログインなしのコメントを、配信の進行に付けたところ（F-31・F-34・F-35）。 */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
class StudioFlowTest {
    private fun TestScope.app(signIn: Boolean = false, publicChat: Boolean = false, remoteJson: String? = null): TestApp {
        val clock = object : Clock {
            override fun monotonicMs() = 1_000_000 + testScheduler.currentTime

            override fun epochMs() = 1_798_000_000_000 + testScheduler.currentTime
        }
        return TestApp(backgroundScope, StandardTestDispatcher(testScheduler), signIn, remoteJson, clock, publicChat = publicChat).also {
            it.graph.start()
            runCurrent()
        }
    }

    private val TestApp.controller get() = graph.controller
    private val TestApp.status get() = graph.controller.status.value
    private val TestApp.studio get() = parts.studio!!

    private fun TestScope.go(app: TestApp, setup: BroadcastSetup = BroadcastSetup(), thumbnail: File? = null) {
        app.controller.openPreview()
        runCurrent()
        app.controller.start(StartRequest.NewBroadcast("朝の散歩", Privacy.UNLISTED, madeForKids = false, setup, thumbnail))
        runCurrent()
    }

    private suspend fun TestScope.goWithKey(app: TestApp) {
        app.graph.keys.save(Secret("abcd-efgh-1234"))
        app.controller.openPreview()
        runCurrent()
        app.controller.start(StartRequest.StreamKey)
        runCurrent()
    }

    /** 絵の読み込みは本物の入出力のスレッドで動くので、終わるまで実時間で待つ。 */
    private suspend fun TestScope.waitUntil(ready: () -> Boolean) {
        repeat(200) {
            runCurrent()
            if (ready()) return
            withContext(Dispatchers.IO) { Thread.sleep(10) }
        }
        error("終わらない")
    }

    private fun picture() = File.createTempFile("thumbnail", ".jpg").apply { writeBytes(ByteArray(1_000) { 1 }) }

    @Test
    fun 設定は始める前と後に分けて当てる() = runTest {
        val app = app(signIn = true)
        go(app, BroadcastSetup("川沿いを歩きます", "19", Latency.LOW, dvr = false), picture())
        assertEquals("川沿いを歩きます", app.api!!.created.single().description)
        assertEquals("playback LOW false", app.studio.calls.first())
        waitUntil { "thumbnail 1000" in app.studio.calls }
        assertTrue("details 19" in app.studio.calls)
        assertEquals(Stage.LIVE, app.status.stage)
        assertEquals(emptySet(), app.status.setupProblems)
    }

    @Test
    fun 変えるところが無ければ_要求を送らない() = runTest {
        val app = app(signIn = true)
        go(app)
        assertEquals(emptyList(), app.studio.calls.filter { it != "statistics" })
    }

    @Test
    fun 設定に全部失敗しても配信は始まり_できなかったものを知らせる() = runTest {
        val app = app(signIn = true)
        listOf("playback", "details", "thumbnail").forEach { app.studio.refused[it] = LiveApiError.FORBIDDEN }
        go(app, BroadcastSetup(categoryId = "19", latency = Latency.ULTRA_LOW), picture())
        assertEquals(Stage.LIVE, app.status.stage)
        waitUntil { SetupPart.THUMBNAIL in app.status.setupProblems }
        assertEquals(SetupPart.entries.toSet(), app.status.setupProblems)
        app.controller.dismissSetupProblems()
        assertEquals(emptySet(), app.status.setupProblems)
        app.controller.end(completeBroadcast = true)
        runCurrent()
        assertEquals(Stage.PREPARING, app.status.stage)
    }

    @Test
    fun 回線の一時的な失敗は_配信を始めたあとにやり直す() = runTest {
        val app = app(signIn = true)
        app.studio.refused["details"] = LiveApiError.TRANSIENT
        go(app, BroadcastSetup(categoryId = "19"))
        assertEquals(emptySet(), app.status.setupProblems)
        app.studio.refused.clear()
        advanceTimeBy(5_100)
        assertEquals(2, app.studio.calls.count { it == "details 19" })
        assertEquals(emptySet(), app.status.setupProblems)
    }

    @Test
    fun 予約は作って当ててから_あとで同じ枠で始める() = runTest {
        val app = app(signIn = true)
        val api = app.api!!
        app.studio.refused["playback"] = LiveApiError.FORBIDDEN
        val made = app.graph.broadcasts.plan(
            BroadcastSetups(app.studio, retryMs = emptyList()),
            NewBroadcast("夜の配信", Privacy.PUBLIC, madeForKids = false, scheduledStartMs = 1_798_100_000_000),
            BroadcastSetup("夜の街です", "19", Latency.LOW),
            thumbnail = null,
        )
        assertEquals(setOf(SetupPart.PLAYBACK), made.problems)
        assertEquals(1_798_100_000_000, made.broadcast.scheduledStartMs)
        assertEquals("夜の街です", api.created.single().description)

        app.controller.openPreview()
        app.controller.start(StartRequest.Continue(made.broadcast.id))
        runCurrent()
        assertEquals(made.broadcast.id, app.status.broadcast?.id)
        assertEquals(1, api.created.size)

        api.nextError = LiveApiError.QUOTA_EXCEEDED
        assertFailsWith<LiveApiException> {
            app.graph.broadcasts.plan(BroadcastSetups(app.studio), NewBroadcast("題", Privacy.PUBLIC, false, scheduledStartMs = 1), BroadcastSetup(), null)
        }
    }

    @Test
    fun 視聴者数と高評価を読み_割り当てが減ると間を空ける() = runTest {
        val app = app(signIn = true)
        app.api!!.viewers = 128
        app.studio.likes = 12
        go(app)
        advanceTimeBy(60_100)
        assertEquals(128L to 12L, app.status.viewers to app.status.likes)
        val before = app.studio.calls.count { it == "statistics" }
        app.parts.chat!!.state.value = ChatHubState(quotaRemaining = 500)
        advanceTimeBy(60_100)
        advanceTimeBy(9 * 60_000)
        assertEquals(before + 1, app.studio.calls.count { it == "statistics" })
    }

    @Test
    fun 移り変わりがまとめに残り_途中で落ちても数えた分が残る() = runTest {
        val app = app(signIn = true)
        app.api!!.viewers = 40
        app.studio.likes = 3
        go(app)
        val now = 1_798_000_000_000 + testScheduler.currentTime
        val author = ChatAuthor("c1", "視聴者A")
        app.parts.chat!!.receive(
            ChatEvent.Text("1", now, author, "こんにちは"),
            ChatEvent.SuperChat("2", now, author, ChatAmount(500_000_000, "JPY", "￥500"), 2),
            ChatEvent.SuperChat("3", now, author, ChatAmount(5_000_000, "USD", "$5.00"), 2),
        )
        advanceTimeBy(121_000)
        assertEquals(2, app.controller.supportTotals.value?.money?.size)
        // ここで落ちたとして、残っているものを別に開く。
        val left = HistoryStore(app.context, app.leftBehind(), app.graph.recordingDirectory, StandardTestDispatcher(testScheduler), app.parts.clock::epochMs)
        left.closeInterrupted(assertNotNull(left.interrupted()).sessionId, null, emptyList())
        val kept = assertNotNull(left.recaps.value.single().insights)
        assertEquals(2, kept.money.size)
        assertEquals(40L, kept.viewers.maxOf { it.value })

        app.controller.end(completeBroadcast = true)
        runCurrent()
        val insights = assertNotNull(app.graph.history.recaps.value.single().insights)
        assertEquals(3L, insights.chat.sumOf { it.value })
        assertEquals(40L, insights.viewers.maxOf { it.value })
        assertEquals(3L, insights.likes)
        assertTrue(MoneyTotal("JPY", 500_000_000, 1) in insights.money)
        assertTrue(MoneyTotal("USD", 5_000_000, 1) in insights.money)
    }

    @Test
    fun ログインなしで_URLからコメントを読む() = runTest {
        val app = app(publicChat = true)
        val public = app.parts.publicChat!!
        public.lives["https://youtu.be/abc"] = PublicLive("abc", "だれかの配信", "chat-9", concurrentViewers = 7)
        public.lives["abc"] = PublicLive("abc", "だれかの配信", "chat-9", concurrentViewers = 9)
        public.lives["no-chat"] = PublicLive("no-chat", "終わった配信", liveChatId = null)
        goWithKey(app)
        val hub = app.parts.chat!!
        assertNull(hub.reading)

        assertNull(app.controller.readPublicChat("no-chat"))
        assertFailsWith<LiveApiException> { app.controller.readPublicChat("missing") }
        assertNull(app.status.publicLive)

        assertNotNull(app.controller.readPublicChat("https://youtu.be/abc"))
        runCurrent()
        assertEquals("chat-9", hub.reading)
        assertTrue(public.isUsed)
        assertEquals(7L, app.status.viewers)
        advanceTimeBy(60_100)
        assertEquals(9L, app.status.viewers)
        hub.receive(ChatEvent.Text("1", 1_798_000_000_000 + testScheduler.currentTime, ChatAuthor("c1", "視聴者A"), "こんにちは"))
        advanceTimeBy(1_100)

        app.controller.stopPublicChat()
        runCurrent()
        assertNull(hub.reading)
        assertNull(app.status.viewers)

        app.controller.end(completeBroadcast = true)
        runCurrent()
        assertEquals(1L, app.graph.history.recaps.value.single().insights?.chat?.sumOf { it.value })
    }

    @Test
    fun 自分の配信では_ログインのほうで読む() = runTest {
        val app = app(signIn = true, publicChat = true)
        go(app)
        assertEquals(false, app.parts.publicChat!!.isUsed)
        assertEquals("chat-1", app.parts.chat!!.reading)
    }

    @Test
    fun 遠隔の設定で_公開の配信のコメントだけを止められる() = runTest {
        val app = app(publicChat = true, remoteJson = """{"version":1,"disable":[{"feature":"PUBLIC_CHAT"}]}""")
        app.parts.publicChat!!.lives["abc"] = PublicLive("abc", "だれかの配信", "chat-9")
        goWithKey(app)
        app.controller.readPublicChat("abc")
        runCurrent()
        assertNull(app.parts.chat!!.reading)
        assertEquals(Stage.LIVE, app.status.stage)
    }

    @Test
    fun 数を読んでいる途中で終えても_次の配信に残らない() = runTest {
        val app = app(signIn = true)
        app.api!!.viewers = 5
        go(app)
        advanceTimeBy(60_100)
        app.controller.end(completeBroadcast = true)
        runCurrent()
        assertNull(app.status.viewers)
        assertNull(app.status.likes)
    }
}
