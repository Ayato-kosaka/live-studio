package app.livecaster.live

import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.core.youtube.BroadcastSetup
import app.livecaster.core.youtube.BroadcastStatus
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.NewBroadcast
import app.livecaster.core.youtube.Privacy
import app.livecaster.data.HistoryStore
import app.livecaster.fake.FakeClock
import app.livecaster.stream.PublishFailure
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Test
import org.junit.runner.RunWith

/** 始める・予約する途中でやめても、チャンネルに空の配信枠を残さない。 */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
class MadeBroadcastsTest {
    private val clock = FakeClock()

    private var running: CoroutineScope? = null

    private fun TestScope.app(from: TestApp? = null): TestApp {
        val directory = from?.directory
        val io = StandardTestDispatcher(testScheduler)
        // 前のアプリは、もう動いていない。
        running?.cancel()
        runCurrent()
        val scope = CoroutineScope(backgroundScope.coroutineContext + Job(backgroundScope.coroutineContext[Job])).also { running = it }
        val app = if (directory == null) TestApp(scope, io, signIn = true, clock = clock) else TestApp(scope, io, signIn = true, clock = clock, directory = directory)
        app.graph.start()
        app.graph.controller.openPreview()
        runCurrent()
        return app
    }

    private val new = StartRequest.NewBroadcast("朝の散歩", Privacy.UNLISTED, madeForKids = false)
    private val TestApp.controller get() = graph.controller
    private val TestApp.left get() = api!!.broadcasts.keys.toList()

    @Test
    fun 始める途中でやめると_作った枠を消す() = runTest {
        val app = app()
        app.parts.neverConnect = true
        app.controller.start(new)
        runCurrent()
        assertEquals(1, app.left.size)
        app.controller.cancelStart()
        runCurrent()
        assertEquals(emptyList(), app.left)
    }

    @Test
    fun 枠の返事を待つあいだにやめても_番号を受け取ってから消す() = runTest {
        val app = app()
        val answered = CompletableDeferred<Unit>()
        app.api!!.whileCreating = answered::await
        app.controller.start(new)
        runCurrent()
        app.controller.cancelStart()
        runCurrent()
        assertEquals(Stage.PREPARING, app.controller.status.value.stage, "返事を待たずに、準備へ戻る")
        assertEquals(1, app.left.size)
        answered.complete(Unit)
        runCurrent()
        assertEquals(emptyList(), app.left)
    }

    @Test
    fun 始められなかったときも消し_始まった枠と続きからの枠は消さない() = runTest {
        val app = app()
        app.parts.nextPublishFailure = PublishFailure.REJECTED
        app.controller.start(new)
        runCurrent()
        assertEquals(StartFailure.REJECTED, app.controller.status.value.startFailure)
        assertEquals(emptyList(), app.left)

        app.controller.start(new)
        runCurrent()
        assertEquals(Stage.LIVE, app.controller.status.value.stage)
        val id = app.left.single()
        app.controller.end(completeBroadcast = false)
        runCurrent()
        app.graph.broadcasts.sweep()
        assertEquals(listOf(id), app.left)

        app.parts.neverConnect = true
        app.controller.start(StartRequest.Continue(id))
        runCurrent()
        app.controller.cancelStart()
        runCurrent()
        assertEquals(listOf(id), app.left)
    }

    @Test
    fun 消せなかった枠は_次にチャンネルを読めたときに消す() = runTest {
        val app = app()
        app.parts.studio!!.refused["delete"] = LiveApiError.TRANSIENT
        app.parts.neverConnect = true
        app.controller.start(new)
        runCurrent()
        app.controller.cancelStart()
        runCurrent()
        val left = app.api!!.broadcasts.values.single()

        // アプリを開き直した。前からある予約には触らない。
        val next = app(from = app)
        next.api!!.put(left)
        next.api.put(left.copy(id = "reserved"))
        next.graph.broadcasts.sweep()
        assertEquals(listOf("reserved"), next.left)
        next.graph.broadcasts.sweep()
        assertEquals(1, next.parts.studio!!.calls.count { it.startsWith("delete") }, "1度消したら、もう頼まない")
    }

    @Test
    fun 消せなかった枠を選んで始めたら_もう消さない() = runTest {
        val app = app()
        app.parts.studio!!.refused["delete"] = LiveApiError.TRANSIENT
        app.parts.neverConnect = true
        app.controller.start(new)
        runCurrent()
        app.controller.cancelStart()
        runCurrent()
        val id = app.left.single()
        app.parts.studio.refused.clear()
        app.controller.start(StartRequest.Continue(id))
        runCurrent()
        app.graph.broadcasts.sweep()
        assertEquals(listOf(id), app.left)
    }

    @Test
    fun 開き直したときに配信中の枠は_終えずに残す() = runTest {
        val app = app()
        app.parts.neverConnect = true
        app.controller.start(new)
        runCurrent()
        val id = app.left.single()
        app.api!!.goLive(id)
        val live = app.api.broadcasts.getValue(id)

        // 番号の控えを消す前に、アプリが落ちた。
        val next = app(from = app)
        next.api!!.put(live)
        next.graph.broadcasts.sweep()
        assertEquals(live.status, next.api.broadcasts.getValue(id).status)
    }

    @Test
    fun 映像が届いて始まっていた枠は_終える() = runTest {
        val app = app()
        app.parts.neverConnect = true
        app.controller.start(new)
        runCurrent()
        val id = app.left.single()
        app.api!!.goLive(id)
        app.controller.cancelStart()
        runCurrent()
        assertEquals(BroadcastStatus.COMPLETE, app.api.broadcasts.getValue(id).status)
    }

    @Test
    fun 予約の途中でやめたら消し_できた予約は残す() = runTest {
        val app = app()
        val answered = CompletableDeferred<Unit>()
        app.api!!.whileCreating = answered::await
        val request = NewBroadcast("夜の配信", Privacy.PUBLIC, madeForKids = false, scheduledStartMs = 1_800_000_000_000)
        val setups = BroadcastSetups(app.parts.studio!!, retryMs = emptyList())
        val job = backgroundScope.launch { app.graph.broadcasts.plan(setups, request, BroadcastSetup(), null) }
        runCurrent()
        job.cancel()
        answered.complete(Unit)
        runCurrent()
        assertEquals(emptyList(), app.left)

        val made = app.graph.broadcasts.plan(setups, request, BroadcastSetup(), null)
        app.graph.broadcasts.sweep()
        assertEquals(listOf(made.broadcast.id), app.left)
    }

    @Test
    fun ログアウトしたら_番号も持ち続けない() = runTest {
        val app = app()
        app.parts.studio!!.refused["delete"] = LiveApiError.TRANSIENT
        app.parts.neverConnect = true
        app.controller.start(new)
        runCurrent()
        app.controller.cancelStart()
        runCurrent()
        assertTrue(app.directory.walk().any { it.name == "made-broadcasts.json" })
        app.controller.forgetYouTube()
        assertTrue(app.directory.walk().none { it.name == "made-broadcasts.json" })
    }

    @Test
    fun ずっと消しに行けなくても_番号は期限で忘れる() = runTest {
        val app = app()
        app.parts.studio!!.refused["delete"] = LiveApiError.TRANSIENT
        app.parts.neverConnect = true
        app.controller.start(new)
        runCurrent()
        app.controller.cancelStart()
        runCurrent()
        val id = app.left.single()
        fun kept() = app.directory.walk().filter { it.name == "made-broadcasts.json" }.any { id in it.readText() }
        clock.nowMs += HistoryStore.KEEP_YOUTUBE_MS - 1
        app.controller.forgetExpired()
        assertTrue(kept())
        clock.nowMs += 1
        app.controller.forgetExpired()
        assertTrue(!kept())
    }

    @Test
    fun 時計が進んでいたあいだに控えた番号も忘れる() = runTest {
        val app = app()
        app.parts.studio!!.refused["delete"] = LiveApiError.TRANSIENT
        app.parts.neverConnect = true
        app.controller.start(new)
        runCurrent()
        app.controller.cancelStart()
        runCurrent()
        val id = app.left.single()
        clock.nowMs -= 100 * 86_400_000L
        app.controller.forgetExpired()
        assertTrue(app.directory.walk().filter { it.name == "made-broadcasts.json" }.none { id in it.readText() })
    }
}
