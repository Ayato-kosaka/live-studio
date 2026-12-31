package app.livecaster.core.chat

import app.livecaster.core.testdata.ChatHubCase
import app.livecaster.core.youtube.ApiMethod
import kotlin.random.Random
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class DefaultChatHubTest {
    private class Rig(
        val scope: TestScope,
        streamScript: List<Script>,
        pollScript: List<Script> = emptyList(),
        streamRest: Script? = null,
        pollRest: Script? = null,
        config: ChatHubConfig = ChatHubConfig(),
    ) {
        val clock = VirtualClock(scope)
        val ledger = FakeLedger(clock)
        val stream = ScriptedSource(ChatSource.Kind.STREAM, clock, *streamScript.toTypedArray(), rest = streamRest)
        val poll = ScriptedSource(ChatSource.Kind.POLL, clock, *pollScript.toTypedArray(), rest = pollRest)
        val hub = DefaultChatHub(scope.backgroundScope, clock, ledger, stream, poll, config, random = Random(1))
        val delivered = ArrayList<ChatEvent>()

        init {
            scope.backgroundScope.launch { hub.batches("recorder").collect { delivered += it.events } }
            scope.runCurrent()
        }

        val connection get() = hub.state.value.connection
    }

    private fun TestScope.advance(ms: Long) {
        advanceTimeBy(ms)
        runCurrent()
    }

    @Test
    fun 共有の見本どおりに_除いて_渡して_固定を外す() {
        for (case in ChatHubCase.all()) runTest {
            val script = case.opens.mapIndexed { i, events ->
                Script.Pages(listOf(ChatPage(events, "t$i")), holdMs = 10_000)
            }
            val rig = Rig(this, script)
            rig.hub.start("chat")
            repeat(case.opens.size) { open ->
                advance(1_000)
                case.pinAfterOpen?.takeIf { it.open == open }?.let { assertTrue(rig.hub.pin(it.eventId), case.name) }
                advance(9_000)
            }
            advance(1_000)
            val state = rig.hub.state.value
            assertEquals(case.expect.delivered, rig.delivered.map { it.dedupeKey }, case.name)
            assertEquals(case.expect.received, state.received, case.name)
            assertEquals(case.expect.receivedSupport, state.receivedSupport, case.name)
            assertEquals(case.expect.duplicates, state.duplicates, case.name)
            assertEquals(case.expect.pinnedId, rig.hub.pinned.value?.id, case.name)
            val shown = rig.hub.display.value.events.map { it.id }
            assertTrue(case.expect.notDisplayed.none { it in shown }, case.name)
        }
    }

    @Test
    fun このアプリの中だけで隠した人は_固定からも消えて出てこず_記録には渡し_戻すと続きから見える() = runTest {
        val x = text("0", by = "x").author
        val pages = listOf(
            page(text("1", by = "x"), text("2", by = "y")),
            page(text("3", by = "x"), superChat("4", by = "x"), text("5", by = "y")),
            page(text("6", by = "x")),
        )
        val rig = Rig(this, pages.map { Script.Pages(listOf(it), 10_000) })
        rig.hub.start("chat")
        advance(1_000)
        assertTrue(rig.hub.pin("1"))
        rig.hub.hideAuthor(x)
        rig.hub.hideAuthor(x)
        assertEquals(listOf(x), rig.hub.hidden.value)
        assertNull(rig.hub.pinned.value)
        assertFalse(rig.hub.pin("1"))
        advance(10_000)
        assertEquals(listOf("2", "5"), rig.hub.display.value.events.map { it.id })
        rig.hub.showAuthor(x.channelId)
        advance(10_000)
        assertEquals(listOf("2", "5", "6"), rig.hub.display.value.events.map { it.id })
        assertEquals(6, rig.delivered.size)
        rig.hub.hideAuthor(x)
        rig.hub.start("別の配信")
        assertEquals(emptyList(), rig.hub.hidden.value)
    }

    @Test
    fun 開き直しは続きの位置から_割り当ては開くたびに1回() = runTest {
        val rig = Rig(this, listOf(Script.Pages(listOf(page(text("1"), token = "A"), page(text("2"), token = "B")), 10_000)))
        rig.hub.start("chat")
        advance(10_100)
        assertEquals(listOf(null, "B"), rig.stream.tokens)
        assertEquals(listOf(ApiMethod.CHAT_STREAM_LIST, ApiMethod.CHAT_STREAM_LIST), rig.ledger.calls)
        assertEquals(listOf("1", "2"), rig.delivered.map { it.id })
    }

    @Test
    fun 画面の更新は毎秒4回まで_普通のコメントだけ間引き_投げ銭は全部出す() = runTest {
        val pages = (0 until 10).map { s ->
            Script.Pages(listOf(ChatPage((0 until 500).map { n -> if (n % 100 == 0) superChat("s$s-$n") else text("t$s-$n") }, "x")), 1_000)
        }
        val rig = Rig(this, pages)
        var updates = 0
        backgroundScope.launch { rig.hub.display.collect { updates++ } }
        // 間隔は割り当てで決まるので、ここでは7秒ごとに500件が届く。
        rig.hub.start("chat")
        advance(80_000)
        assertEquals(5_000, rig.hub.state.value.received)
        assertEquals(5_000, rig.delivered.size)
        val display = rig.hub.display.value
        assertEquals(50, display.events.count { it is ChatEvent.SuperChat })
        val shownTexts = display.events.count { it is ChatEvent.Text }
        assertEquals(4_950L, shownTexts + display.skippedTexts)
        assertTrue(shownTexts in 1..400)
        assertTrue(updates <= 80 * 4 + 1, "$updates")
    }

    @Test
    fun 画面の1回の更新で足す普通のコメントは上限まで() = runTest {
        val rig = Rig(this, listOf(Script.Pages(listOf(ChatPage((0 until 100).map { text("$it") }, "x")), 60_000)))
        val sizes = ArrayList<Int>()
        backgroundScope.launch { rig.hub.display.collect { sizes += it.events.size } }
        rig.hub.start("chat")
        advance(5_000)
        assertEquals(40, rig.hub.display.value.events.size)
        assertEquals((60 until 100).map { "$it" }, rig.hub.display.value.events.map { it.id })
        assertTrue(sizes.zipWithNext { a, b -> b - a }.all { it <= 10 }, "$sizes")
    }

    @Test
    fun 保持は普通のコメントと投げ銭で別に数え_それぞれ新しい順に上限まで() = runTest {
        val config = ChatHubConfig(retainedEvents = 20, retainedSupport = 12, dedupeWindow = 100)
        val pages = (0 until 30).map { s -> page(*Array(10) { if (it == 0) superChat("s$s") else text("t$s-$it") }) }
        val rig = Rig(this, pages.map { Script.Pages(listOf(it), 10_000) }, config = config)
        rig.hub.start("chat")
        advance(310_000)
        val shown = rig.hub.display.value.events
        assertEquals((18 until 30).map { "s$it" }, shown.filter { it is ChatEvent.SuperChat }.map { it.id })
        assertEquals(30, rig.hub.state.value.receivedSupport, "一覧から外しても、数は変わらない")
        assertEquals(20, shown.count { it is ChatEvent.Text })
        assertEquals("t29-9", shown.last().id)
    }

    @Test
    fun 普通のコメントが大量に流れた後で_固定中の投げ銭が再び届いても二度渡さない() = runTest {
        val config = ChatHubConfig(retainedEvents = 10, retainedSupport = 10, dedupeWindow = 50)
        val rig = Rig(
            this,
            listOf(
                Script.Pages(listOf(page(superChat("big"))), 10_000),
                Script.Pages(listOf(ChatPage((0 until 500).map { text("$it") }, "x")), 10_000),
                Script.Pages(listOf(page(superChat("big"))), 10_000),
            ),
            config = config,
        )
        rig.hub.start("chat")
        advance(31_000)
        assertEquals(1, rig.delivered.count { it.id == "big" })
        assertEquals(1, rig.hub.state.value.duplicates)
    }

    @Test
    fun 遅い受け手がいても_ほかの受け手と取得は止まらない() = runTest {
        val config = ChatHubConfig(subscriberCapacity = 10)
        val pages = (0 until 5).map { s -> page(*Array(10) { if (it == 0) superChat("s$s") else text("t$s-$it") }) }
        val rig = Rig(this, pages.map { Script.Pages(listOf(it), 10_000) }, config = config)
        val slow = ArrayList<ChatBatch>()
        backgroundScope.launch {
            rig.hub.batches("slow").collect {
                slow += it
                if (slow.size == 1) kotlinx.coroutines.delay(100_000)
            }
        }
        runCurrent()
        rig.hub.start("chat")
        advance(60_000)
        assertEquals(50, rig.delivered.size)
        assertEquals(1, slow.size)
        advance(60_000)
        assertEquals(2, slow.size)
        assertEquals(30, slow[1].missedTexts)
        assertEquals(listOf("s1", "s2", "s3", "s4"), slow[1].events.filterIsInstance<ChatEvent.SuperChat>().map { it.id })
        assertEquals(10, slow[1].events.size)
        assertTrue(checkNotNull(rig.hub.takeMaxDeliveryLagMs()) >= 80_000)
        assertNull(rig.hub.takeMaxDeliveryLagMs())
    }

    @Test
    fun 手元の削除と追放はすぐ効き_後から届いた分も出さない() = runTest {
        val rig = Rig(
            this,
            listOf(
                Script.Pages(listOf(page(text("1", "x"), text("2", "y"), superChat("3", "x"))), 10_000),
                Script.Pages(listOf(page(text("4", "x"), text("5", "y"))), 10_000),
            ),
        )
        rig.hub.start("chat")
        advance(500)
        assertTrue(rig.hub.pin("1"))
        rig.hub.removeLocally("2")
        assertEquals("1", rig.hub.pinned.value?.id)
        rig.hub.removeAuthorLocally("UC-x")
        assertNull(rig.hub.pinned.value)
        assertFalse(rig.hub.pin("1"))
        advance(20_000)
        assertEquals(listOf("5"), rig.hub.display.value.events.map { it.id })
        assertEquals(5, rig.delivered.size, "記録には全部渡す")
    }

    @Test
    fun 追放より前の投稿は隠し_時間切れや解除の後の投稿は見せる() = runTest {
        val banned = ChatEvent.UserBanned("b", START_EPOCH_MS + 100, "UC-x", 60)
        val rig = Rig(
            this,
            listOf(
                Script.Pages(listOf(page(text("1", "x", START_EPOCH_MS), banned, text("late", "x", START_EPOCH_MS + 50))), 10_000),
                Script.Pages(listOf(page(text("back", "x", START_EPOCH_MS + 70_000))), 10_000),
            ),
        )
        rig.hub.start("chat")
        rig.hub.removeAuthorLocally("UC-x")
        advance(20_000)
        assertEquals(listOf("back"), rig.hub.display.value.events.map { it.id })
    }

    @Test
    fun 追放の知らせが手元の削除より先に届いても_解除の後の投稿は見せる() = runTest {
        val banned = ChatEvent.UserBanned("b", START_EPOCH_MS + 100, "UC-x", 60)
        val rig = Rig(
            this,
            listOf(
                Script.Pages(listOf(page(text("1", "x", START_EPOCH_MS), banned)), 10_000),
                Script.Pages(listOf(page(text("back", "x", START_EPOCH_MS + 70_000))), 10_000),
            ),
        )
        rig.hub.start("chat")
        advance(500)
        rig.hub.removeAuthorLocally("UC-x")
        advance(20_000)
        assertEquals(listOf("back"), rig.hub.display.value.events.map { it.id })
    }

    @Test
    fun 回線断は間隔を延ばしながら続け_3回失敗したらlistに替え_しばらくしてstreamに戻る() = runTest {
        val fail = Script.Fail(ChatSourceError.TRANSIENT)
        val rig = Rig(
            this, listOf(fail, fail, fail),
            streamRest = Script.Pages(listOf(page(text("s"))), 10_000),
            pollRest = Script.Pages(listOf(page(text("p"), polling = 5_000))),
        )
        rig.hub.start("chat")
        runCurrent()
        assertEquals(ChatConnection.RETRYING, rig.connection)
        advance(20_000)
        val waits = rig.stream.openedAt.zipWithNext { a, b -> b - a }
        assertTrue(waits[0] in 750..1_250 && waits[1] in 1_500..2_500, "$waits")
        assertEquals(ChatConnection.LIVE, rig.connection)
        assertEquals(ChatSource.Kind.POLL, rig.hub.state.value.sourceKind)
        advance(6 * 60_000)
        assertEquals(ChatSource.Kind.STREAM, rig.hub.state.value.sourceKind)
        assertEquals(listOf("p", "s"), rig.delivered.map { it.id })
    }

    @Test
    fun 長い圏外でもあきらめず_戻れば続きから読む() = runTest {
        val rig = Rig(
            this,
            listOf(Script.Pages(listOf(page(text("1"), token = "A")), 10_000)) + List(40) { Script.Fail(ChatSourceError.TRANSIENT) },
            pollScript = List(40) { Script.Fail(ChatSourceError.TRANSIENT) },
            streamRest = Script.Pages(listOf(page(text("2"), token = "B")), 10_000),
            pollRest = Script.Pages(listOf(page(text("2"), token = "B"))),
        )
        rig.hub.start("chat")
        advance(12 * 60_000)
        assertEquals(ChatConnection.RETRYING, rig.connection)
        advance(30 * 60_000)
        assertEquals(ChatConnection.LIVE, rig.connection)
        assertEquals(listOf("A"), rig.stream.tokens.subList(1, 41).distinct())
        assertEquals("A", rig.poll.tokens.first())
        assertEquals(listOf("1", "2"), rig.delivered.map { it.id })
    }

    @Test
    fun listは返された間隔より速く読まない() = runTest {
        val rig = Rig(
            this, listOf(Script.Fail(ChatSourceError.UNSUPPORTED)),
            pollRest = Script.Pages(listOf(page(polling = 9_000))),
        )
        rig.hub.start("chat")
        advance(60_000)
        assertTrue(rig.poll.openedAt.size >= 5)
        assertTrue(rig.poll.openedAt.zipWithNext { a, b -> b - a }.all { it >= 9_000 })
    }

    @Test
    fun listが1回で読み切れない量なら_節約より取りこぼさないことを優先する() = runTest {
        val full = ChatPage(List(1_800) { text("t$it") }, "x", 2_000)
        val rig = Rig(this, listOf(Script.Fail(ChatSourceError.UNSUPPORTED)), pollRest = Script.Pages(listOf(full)))
        rig.hub.start("chat")
        advance(10_000)
        assertEquals(listOf(2_000L), rig.poll.openedAt.zipWithNext { a, b -> b - a }.distinct())
    }

    @Test
    fun 速すぎると言われたら間隔を延ばし_待ち時間の指定に従う() = runTest {
        val rig = Rig(
            this,
            listOf(
                Script.Fail(ChatSourceError.RATE_LIMITED),
                Script.Fail(ChatSourceError.RATE_LIMITED, retryAfterMs = 42_000),
            ),
        )
        rig.hub.start("chat")
        advance(60_000)
        assertEquals(listOf(5_000L, 42_000L), rig.stream.openedAt.zipWithNext { a, b -> b - a })
    }

    @Test
    fun 認可切れは1回だけ開き直し_だめなら止める() = runTest {
        val denied = Script.Fail(ChatSourceError.UNAUTHORIZED)
        val once = Rig(this, listOf(denied, Script.Pages(listOf(page(text("1"))), 60_000)))
        once.hub.start("chat")
        runCurrent()
        assertEquals(ChatConnection.LIVE, once.connection)

        val twice = Rig(this, listOf(denied, denied, Script.Pages(listOf(page(text("1"))), 60_000)))
        twice.hub.start("chat")
        advance(60_000)
        assertEquals(ChatConnection.AUTH_REQUIRED, twice.connection)
        assertEquals(2, twice.stream.openedAt.size)
        // ログインし直したら、同じ配信のまま再開できる。
        twice.hub.start("chat")
        advance(1_000)
        assertEquals(ChatConnection.LIVE, twice.connection)
    }

    @Test
    fun streamの権限エラーはlistで確かめてから止める() = runTest {
        val denied = Script.Fail(ChatSourceError.FORBIDDEN)
        val works = Rig(this, listOf(denied), pollRest = Script.Pages(listOf(page(text("1"), polling = 5_000))))
        works.hub.start("chat")
        advance(10 * 60_000)
        assertEquals(ChatConnection.LIVE, works.connection)
        assertEquals(1, works.stream.openedAt.size)

        val both = Rig(this, listOf(denied), listOf(denied))
        both.hub.start("chat")
        advance(1_000)
        assertEquals(ChatConnection.AUTH_REQUIRED, both.connection)
    }

    @Test
    fun 続きの位置が無効なら先頭から開き直す() = runTest {
        val rig = Rig(
            this,
            listOf(
                Script.Pages(listOf(page(text("1"), token = "old")), 10_000),
                Script.Fail(ChatSourceError.PAGE_TOKEN_INVALID),
                Script.Pages(listOf(page(text("1"), text("2"))), 60_000),
            ),
        )
        rig.hub.start("chat")
        advance(11_000)
        assertEquals(listOf(null, "old", null), rig.stream.tokens)
        assertEquals(listOf("1", "2"), rig.delivered.map { it.id })
    }

    @Test
    fun 開くたびに続きの位置が無効になっても_割り当てを一気に使わない() = runTest {
        val rig = Rig(this, emptyList(), streamRest = Script.Fail(ChatSourceError.PAGE_TOKEN_INVALID, after = listOf(page(text("1")))))
        rig.hub.start("chat")
        advance(60_000)
        assertTrue(rig.stream.openedAt.size <= 12, "${rig.stream.openedAt}")
    }

    @Test
    fun 配信が終わったら止める() = runTest {
        val rig = Rig(this, listOf(Script.Pages(listOf(page(text("1"))), 10_000), Script.Fail(ChatSourceError.CHAT_ENDED)))
        rig.hub.start("chat")
        advance(60_000)
        assertEquals(ChatConnection.ENDED, rig.connection)
        assertEquals(2, rig.stream.openedAt.size)
        assertEquals(1, rig.hub.display.value.events.size, "最後の表示は残す")
    }

    @Test
    fun 使い切ったら止めて知らせ_日付が変わったら続きから読む() = runTest {
        val rig = Rig(
            this,
            listOf(
                Script.Pages(listOf(page(text("1"), token = "A")), 10_000),
                Script.Fail(ChatSourceError.QUOTA_EXCEEDED),
                Script.Pages(listOf(page(text("2"))), 60_000),
            ),
        )
        rig.hub.start("chat")
        advance(15_000)
        assertEquals(ChatConnection.QUOTA_EXHAUSTED, rig.connection)
        assertEquals(0, rig.hub.state.value.quotaRemaining)
        advance(19 * 3_600_000L)
        assertEquals(2, rig.stream.openedAt.size)
        advance(3_600_000L + 60_000)
        assertEquals(ChatConnection.LIVE, rig.connection)
        assertEquals("A", rig.stream.tokens[2])
        assertEquals(listOf("1", "2"), rig.delivered.map { it.id })
    }

    @Test
    fun 使うほど間隔が延び_追放と終了の分を残して止まる() = runTest {
        val rig = Rig(this, emptyList(), streamRest = Script.Pages(listOf(page(text("a"))), 10_000))
        rig.ledger.resetsAt = START_EPOCH_MS + 40 * 3_600_000L
        rig.hub.start("chat")
        advance(2 * 3_600_000L)
        val opened = rig.stream.openedAt
        assertEquals(10_000, opened[1] - opened[0])
        assertTrue(opened.last() - opened[opened.size - 2] in 11_000..13_000, "2時間では、まだほとんど休まない")
        advance(8 * 3_600_000L)
        val at10h = opened.last() - opened[opened.size - 2]
        assertTrue(at10h in 60_000..100_000, "$at10h")
        advance(13 * 3_600_000L)
        assertEquals(ChatConnection.LIVE, rig.connection, "23時間は保つ")
        assertTrue(opened.last() - opened[opened.size - 2] <= 15 * 60_000)
        advance(10 * 3_600_000L)
        assertEquals(ChatConnection.QUOTA_EXHAUSTED, rig.connection)
        assertTrue(rig.ledger.left in 200..225, "${rig.ledger.left}")
    }

    @Test
    fun 節約が要るようになったら_静かなあいだだけ長く休み_1件届けば戻す() = runTest {
        val rig = Rig(this, emptyList(), streamRest = Script.Pages(listOf(page()), 10_000))
        rig.ledger.left = 6_220
        rig.hub.start("chat")
        advance(10 * 60_000L)
        val gaps = rig.stream.openedAt.zipWithNext { a, b -> b - a }
        assertTrue(gaps.first() in 11_900..12_200, "はじめは、残りから決まる間隔だけ: ${gaps.first()}")
        assertTrue(gaps.last() in 21_900..22_500, "静かなら10秒まで足す: ${gaps.last()}")

        val fresh = Rig(this, emptyList(), streamRest = Script.Pages(listOf(page()), 10_000))
        fresh.hub.start("chat")
        advance(10 * 60_000L)
        assertEquals(setOf(10_000L), fresh.stream.openedAt.zipWithNext { a, b -> b - a }.toSet(), "余っているあいだは、静かでも休まない")
    }

    @Test
    fun 視聴者数は_残りが減ったら読む間隔を延ばす() {
        val pacer = QuotaPacer()
        assertEquals(listOf(60_000L, 180_000L, 600_000L), listOf(10_000, 4_999, 1_499).map(pacer::statisticsPeriodMs))
    }

    @Test
    fun 同じ配信でstartを重ねても1本_別の配信なら0から() = runTest {
        val rig = Rig(this, listOf(Script.Pages(listOf(page(text("1"), text("1"))), 60_000), Script.Pages(listOf(page(text("9"))), 60_000)))
        rig.hub.start("chat")
        rig.hub.start("chat")
        advance(1_000)
        rig.hub.start("chat")
        advance(1_000)
        assertEquals(1, rig.stream.openedAt.size)
        assertEquals(1, rig.hub.state.value.duplicates)
        rig.hub.pin("1")
        rig.hub.start("other")
        advance(1_000)
        assertEquals(1, rig.hub.state.value.received)
        assertEquals(0, rig.hub.state.value.duplicates)
        assertNull(rig.hub.pinned.value)
        assertEquals(listOf("9"), rig.hub.display.value.events.map { it.id })
        assertNull(rig.stream.tokens[1])
    }

    @Test
    fun 止めても表示と固定は残り_同じ配信で再開したら二度渡さない() = runTest {
        val rig = Rig(
            this,
            listOf(
                Script.Pages(listOf(page(text("1"), superChat("2"), token = "A")), 60_000),
                Script.Pages(listOf(page(superChat("2"), text("3"))), 60_000),
            ),
        )
        rig.hub.start("chat")
        advance(1_000)
        rig.hub.pin("1")
        rig.hub.stop()
        advance(10_000)
        assertEquals(ChatConnection.STOPPED, rig.connection)
        assertEquals(1, rig.stream.openedAt.size)
        assertEquals(2, rig.hub.display.value.events.size)
        assertEquals("1", rig.hub.pinned.value?.id)
        rig.hub.start("chat")
        advance(1_000)
        assertEquals("A", rig.stream.tokens[1])
        assertEquals(listOf("1", "2", "3"), rig.delivered.map { it.id })
    }

    @Test
    fun 取得口の思わぬ失敗でも止まらない() = runTest {
        val rig = Rig(this, listOf(Script.Crash(IllegalStateException("x")), Script.Pages(listOf(page(text("1"))), 60_000)))
        rig.hub.start("chat")
        advance(5_000)
        assertEquals(ChatConnection.LIVE, rig.connection)
    }

    @Test
    fun 受け手がやめたら渡し待ちを片づける() = runTest {
        val rig = Rig(this, listOf(Script.Pages(listOf(page(text("1"))), 60_000)))
        val job = backgroundScope.launch {
            rig.hub.batches("gone").collect { awaitCancellation() }
        }
        runCurrent()
        job.cancel()
        rig.hub.start("chat")
        advance(1_000)
        assertEquals(listOf("1"), rig.delivered.map { it.id })
        assertTrue(currentTime > 0)
    }

    @Test
    fun 前の回の投げ銭は一覧に戻し_もう一度届いても渡さず数えない() = runTest {
        val gift = ChatEvent.Gift("g", START_EPOCH_MS, text("0").author, "花", 10, comboCount = 3)
        val earlier = EarlierSupport(listOf(superChat("1"), superChat("2"), gift), removedIds = setOf("2"))
        val pages = listOf(page(superChat("1"), superChat("2"), gift.copy(comboCount = 2), superChat("3")))
        val rig = Rig(this, listOf(Script.Pages(pages, 10_000)))
        rig.hub.start("chat", earlier)
        advance(1_000)
        assertEquals(listOf("1", "g", "3"), rig.hub.display.value.events.map { it.id })
        assertEquals(listOf("3"), rig.delivered.map { it.id })
        assertEquals(1, rig.hub.state.value.receivedSupport)
        rig.hub.start("別の配信")
        advance(1_000)
        assertEquals(emptyList(), rig.hub.display.value.events)
    }
}
