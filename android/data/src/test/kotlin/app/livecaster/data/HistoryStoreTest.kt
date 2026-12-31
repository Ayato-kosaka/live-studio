package app.livecaster.data

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import androidx.test.core.app.ApplicationProvider
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.metrics.MarkKind
import app.livecaster.core.metrics.SessionMark
import app.livecaster.core.youtube.MyChannel
import app.livecaster.core.youtube.PublicLive
import app.livecaster.store.Destination
import java.io.File
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class HistoryStoreTest {
    @get:Rule
    val folder = TemporaryFolder()
    private var now = T0
    private val directory get() = File(folder.root, "private")
    private val recordings by lazy { folder.newFolder("recordings") }

    private fun TestScope.open() =
        HistoryStore(ApplicationProvider.getApplicationContext<Context>(), directory, recordings, StandardTestDispatcher(testScheduler)) { now }

    /** アプリが落ちて、開き直した。 */
    private suspend fun TestScope.reopen(store: HistoryStore): HistoryStore {
        store.close()
        return open().also { it.tidy() }
    }

    private suspend fun HistoryStore.finished(id: String = "s1", at: Long = T0, broadcast: String = "broadcast01", chat: List<ChatEvent> = emptyList()) {
        val record = begin(start(id, at, broadcast(broadcast)))
        record.chat(chat)
        record.finish(recap(id, at))
    }

    @Test
    fun aRecapComesBackWithItsNumbers() = runTest {
        val store = open()
        store.tidy()
        val record = store.begin(start(title = "入れた題"))
        for (second in 0 until 130) record.sample(sample(second, dropped = second / 60L))
        record.mark(SessionMark(1_000, MarkKind.ERROR, "https://example.com/?key=secret で失敗"))
        now = T0 + 70_000
        record.statistics(viewers = 120, likes = 8)
        record.statistics(viewers = 90, likes = null)
        record.chat(listOf(text(1), text(2), superChat(3), superChat(65, yen = 1_000)))
        val file = File(recordings, "live-1.mp4").apply { writeText("中身") }
        record.recording("live-1.mp4", 1, T0)
        record.recorded(listOf(file))
        record.finish(recap(leftOpen = "broadcast01"))

        for (reopened in listOf(store, reopen(store))) {
            val saved = reopened.recaps.value.single()
            assertEquals("朝の散歩", saved.title)
            assertEquals("https://www.youtube.com/watch?v=broadcast01", saved.watchUrl)
            assertEquals("broadcast01", saved.leftOpenBroadcastId)
            assertEquals(listOf(file.path), saved.recordings)
            assertEquals(summary().copy(peakViewers = 120, chatReceived = 4), saved.summary)
            assertEquals(1_500L to 2, saved.insights.yen())
            assertEquals(8, saved.insights?.likes)
        }
    }

    @Test
    fun aRecapWithoutYouTubeUsesTheTitleTheUserTyped() = runTest {
        val store = open()
        store.begin(start(broadcast = null, title = "手で入れた題")).finish(recap())
        val saved = store.recaps.value.single()
        assertEquals("手で入れた題", saved.title)
        assertNull(saved.watchUrl)
        assertNull(saved.insights)
    }

    @Test
    fun measurementsAreWrittenOnceAMinuteAndSupportWithinASecond() = runTest {
        val store = open()
        val record = store.begin(start())
        val job = launch { record.run() }
        runCurrent()
        assertEquals(1, count("live_session"), "始めた印は、すぐ書く")
        for (second in 0 until 60) record.sample(sample(second))
        advanceTimeBy(5_000)
        assertEquals(0, count("session_minute"), "1分たつまで書かない")
        record.sample(sample(60))
        advanceTimeBy(1_001)
        assertEquals(1, count("session_minute"))

        record.chat(listOf(text(1), superChat(1)))
        record.chat(listOf(superChat(2)))
        runCurrent()
        assertEquals(0, count("support_event"))
        advanceTimeBy(1_001)
        assertEquals(2, count("support_event"))
        job.cancel()
        store.close()
        assertEquals(emptyList(), leftIn(directory, "普通のコメント"), "普通のコメントは残さない")
    }

    @Test
    fun minutesKeepWhatHappenedInThatMinute() = runTest {
        val store = open()
        val record = store.begin(start())
        for (second in 0 until 120) record.sample(sample(second, dropped = if (second < 60) 5 else 9))
        record.finish(recap())
        val rows = assertNotNull(store.use { it.minutes("s1") })
        assertContentEquals(listOf(0L, 1L), rows.map { it.minuteIndex })
        assertContentEquals(listOf(5L, 4L), rows.map { it.droppedByNetwork }, "累計ではなく、その1分の数")
        assertEquals(listOf("P1080", "P1080"), rows.map { it.resolution })
    }

    @Test
    fun theSameBroadcastContinuesAfterACrash() = runTest {
        val store = open()
        val record = store.begin(start())
        record.chat(listOf(superChat(1), superChat(2), superChat(3)))
        record.alerted(superChat(1))
        record.chat(listOf(ChatEvent.Deleted("sc-3", T0 + 9_000)))
        now = T0 + 90_000
        assertTrue(record.flush())

        val after = reopen(store)
        assertEquals(emptyList(), after.recaps.value, "途中の配信は、まだまとめではない")
        val left = assertNotNull(after.interrupted())
        assertEquals("broadcast01" to Destination.ACCOUNT, left.broadcastId to left.destination)
        assertEquals("朝の散歩", left.title)
        after.closeInterrupted("s1", summary = null, files = emptyList())
        assertNull(after.interrupted())
        assertEquals(90_000, after.recaps.value.single().summary.durationMs)

        val second = after.begin(start("s2", now))
        val earlier = after.earlier("broadcast01")
        assertEquals(listOf("sc-1", "sc-2", "sc-3"), earlier.support.events.map { it.id })
        assertEquals(superChat(1), earlier.support.events.first(), "名前・本文・金額が元のまま")
        assertEquals(setOf("sc-3"), earlier.support.removedIds)
        assertEquals("", earlier.support.events.last().author.displayName, "消された投稿の名前は残さない")
        assertEquals(listOf("sc-2"), earlier.waiting.map { it.id }, "鳴らしたものと、消されたものは、もう鳴らさない")
        second.alerted(superChat(2))
        assertTrue(second.flush())
        assertEquals(emptyList(), after.earlier("broadcast01").waiting)
    }

    @Test
    fun onlyTheNewestCrashIsOffered() = runTest {
        val store = open()
        store.begin(start("s1")).flush()
        store.begin(start("s2", T0 + 1, broadcast("broadcast02"))).flush()
        val after = reopen(store)
        assertEquals("s2", after.interrupted()?.sessionId)
        after.closeInterrupted("s2", null, emptyList())
        assertNull(after.interrupted())
        assertEquals(listOf("s2", "s1"), after.recaps.value.map { it.id })
    }

    @Test
    fun aGiftComboGrowsInOneRowAndRingsAgain() = runTest {
        val store = open()
        val record = store.begin(start())
        fun gift(combo: Int) = ChatEvent.Gift("g-1", T0 + 1_000, author(1), "花", 100, combo)
        record.chat(listOf(gift(1)))
        record.alerted(gift(1))
        record.chat(listOf(gift(3)))
        record.alerted(gift(1))
        record.flush()
        val saved = store.earlier("broadcast01")
        assertEquals(listOf(gift(3)), saved.support.events)
        assertEquals(listOf(gift(3)), saved.waiting, "増えた分は、まだ鳴らしていない")
        record.alerted(gift(3))
        record.finish(recap())
        assertEquals(300, store.recaps.value.single().insights?.jewels)
    }

    @Test
    fun aBannedPersonLeavesNoNameButTheAmountStays() = runTest {
        val store = open()
        val record = store.begin(start())
        record.chat(listOf(superChat(1), ChatEvent.UserBanned("ban", T0 + 5_000, "channel-1")))
        record.finish(recap())
        assertEquals(500L to 1, store.recaps.value.single().insights.yen())
        store.tidy()
        store.close()
        assertEquals(emptyList(), leftIn(directory, "送った人1", "ひとこと1", "channel-1"))
    }

    @Test
    fun whatCameFromYouTubeIsGoneAfter28Days() = runTest {
        val store = open()
        store.finished(chat = listOf(superChat(1), text(2)))
        now = T0 + 28 * DAY - 1
        store.tidy()
        assertEquals("朝の散歩", store.recaps.value.single().title)
        now = T0 + 28 * DAY
        store.tidy()
        val left = store.recaps.value.single()
        assertEquals("" to null, left.title to left.watchUrl)
        assertNull(left.insights)
        assertEquals(summary(), left.summary, "端末で測った数は残る")
        store.close()
        assertEquals(emptyList(), leftIn(directory, "朝の散歩", "送った人1", "ひとこと1", "broadcast01"), "ファイルの中にも残さない")
    }

    @Test
    fun aClockThatWasAheadDoesNotKeepYouTubeDataForever() = runTest {
        val store = open()
        now = T0 + 400 * DAY
        store.finished()
        now = T0
        store.tidy()
        assertEquals("", store.recaps.value.single().title)
    }

    @Test
    fun oldMeasurementsAreDroppedAfterAYearButTheRecapStays() = runTest {
        val store = open()
        val record = store.begin(start())
        for (second in 0 until 61) record.sample(sample(second))
        record.mark(SessionMark(0, MarkKind.STREAM_STARTED))
        record.finish(recap())
        now = T0 + 366 * DAY
        store.tidy()
        assertEquals(0, store.use { it.minutes("s1").size + it.events("s1").size })
        assertEquals(summary(), store.recaps.value.single().summary)
    }

    @Test
    fun signingOutRemovesTheAccountDataAtOnce() = runTest {
        val store = open()
        store.channelVerified(MyChannel("me", "私のチャンネル"))
        store.finished(chat = listOf(superChat(1)))
        val key = store.begin(start("s2", T0 + 1, broadcast = null))
        key.watch(PublicLive("publicVideo", "公開の題", "chat"))
        key.chat(listOf(text(5)))
        key.finish(recap("s2", T0 + 1))
        assertTrue(store.hasAccountData())

        assertTrue(store.forgetAccount())
        assertFalse(store.hasAccountData())
        assertEquals(listOf("公開の題", ""), store.recaps.value.map { it.title }, "ログインなしで読んだ分は、この操作では消さない")
        assertTrue(store.forgetYouTube())
        assertEquals(listOf("", ""), store.recaps.value.map { it.title })
        store.close()
        assertEquals(emptyList(), leftIn(directory, "私のチャンネル", "朝の散歩", "公開の題", "送った人1", "ひとこと1"))
    }

    @Test
    fun signingOutDuringABroadcastStopsRecordingYouTube() = runTest {
        val store = open()
        val record = store.begin(start())
        record.chat(listOf(superChat(1)))
        record.forgetYouTube()
        store.forgetAccount()
        record.chat(listOf(superChat(2)))
        record.statistics(viewers = 5, likes = 1)
        record.broadcast(broadcast(title = "直した題"))
        record.finish(recap())
        val saved = store.recaps.value.single()
        assertEquals("", saved.title)
        assertNull(saved.insights)
        assertNull(saved.summary.peakViewers)
        assertEquals(0, count("support_event"))
    }

    @Test
    fun anotherChannelDoesNotInheritTitles() = runTest {
        val store = open()
        store.finished()
        store.channelVerified(MyChannel("first", "最初"))
        assertEquals("朝の散歩", store.recaps.value.single().title, "持ち主の分からなかった枠は、確かめたチャンネルのもの")
        store.accountChanged()
        store.channelVerified(MyChannel("second", "次"))
        assertEquals("", store.recaps.value.single().title)
    }

    @Test
    fun switchingBeforeTheOwnerWasKnownDropsTheTitles() = runTest {
        val store = open()
        store.finished()
        store.accountChanged()
        assertEquals("", store.recaps.value.single().title)
    }

    @Test
    fun aStaleMarkToForgetIsHonouredOnTheNextStart() = runTest {
        val store = open()
        store.finished()
        store.close()
        // 消している途中で落ちた。
        File(directory, "history.db.forget").writeText("")
        val after = open()
        after.tidy()
        assertEquals("", after.recaps.value.single().title)
        assertFalse(File(directory, "history.db.forget").exists())
    }

    @Test
    fun removingARecapKeepsTheOthers() = runTest {
        val store = open()
        store.finished("s1", T0, "broadcast01")
        val record = store.begin(start("s2", T0 + 1, broadcast("broadcast02")))
        record.recorded(listOf(File(recordings, "live-2.mp4").apply { writeText("a") }))
        record.finish(recap("s2", T0 + 1))
        store.remove("s2")
        assertEquals(1, count("youtube_broadcast"), "ほかの回が使っていない枠も消す")
        assertEquals(listOf("s1"), store.recaps.value.map { it.id })
        assertEquals(0, count("recording_file"))
    }

    @Test
    fun moreThanThirtyRecapsAreKept() = runTest {
        val store = open()
        repeat(35) { store.finished("s$it", T0 + it, "broadcast-$it") }
        assertEquals(35, store.recaps.value.size)
        assertEquals("s34", store.recaps.value.first().id)
    }

    @Test
    fun anUnfinishedRecordingIsKeptOnlyWhenItsFileWasClosed() = runTest {
        val store = open()
        val record = store.begin(start())
        record.recording("live-1.mp4", 1, T0)
        record.recording("live-2.mp4", 2, T0 + 1)
        record.flush()
        File(recordings, "live-1.mp4").writeText("中身")
        val extra = File(recordings, "live-0.mp4").apply { writeText("前") }
        val after = reopen(store)
        after.closeInterrupted("s1", summary(), listOf(extra))
        val saved = after.recaps.value.single()
        assertEquals(setOf("live-0.mp4", "live-1.mp4"), saved.recordings.map { File(it).name }.toSet())
        assertTrue(saved.recordingInterrupted)
        assertEquals(summary().durationMs, saved.summary.durationMs)
    }

    // ---- 書けないとき・壊れたとき

    @Test
    fun aFileFromANewerVersionIsLeftAlone() = runTest {
        directory.mkdirs()
        val file = File(directory, "history.db")
        SQLiteDatabase.openOrCreateDatabase(file, null).use {
            it.execSQL("CREATE TABLE later(a)")
            it.version = 9
        }
        val before = file.readBytes()
        val store = open()
        store.tidy()
        assertEquals(setOf(StoreProblem.NEWER), store.problems.value)
        store.finished()
        assertEquals("s1", store.recaps.value.single().id, "この起動のあいだは、一覧に出る")
        assertContentEquals(before, file.readBytes())
    }

    @Test
    fun aBrokenFileIsSetAsideAndReplaced() = runTest {
        now = System.currentTimeMillis()
        directory.mkdirs()
        File(directory, "history.db").writeBytes(ByteArray(8192) { (it * 31).toByte() })
        val store = open()
        store.tidy()
        assertEquals(setOf(StoreProblem.REPLACED), store.problems.value)
        assertTrue(File(directory, "history.db.broken-1").exists())
        store.finished()
        val after = reopen(store)
        assertEquals("朝の散歩", after.recaps.value.single().title)
        now += 2 * DAY
        after.tidy()
        assertFalse(File(directory, "history.db.broken-1").exists(), "中の名前と本文の期限を見られないので、長くは置かない")
    }

    @Test
    fun aRecapIsShownAndWrittenLaterWhenTheDatabaseCannotBeWritten() = runTest {
        val store = open()
        store.finished("s0", T0 - 1, "broadcast00")
        val record = store.begin(start())
        record.chat(listOf(superChat(1)))
        // 別の接続が書いたままにして、書けない状態を作る。
        val other = SQLiteDatabase.openDatabase(File(directory, "history.db").path, null, SQLiteDatabase.OPEN_READWRITE)
        other.beginTransaction()
        record.finish(recap())
        assertEquals(listOf("s1", "s0"), store.recaps.value.map { it.id })
        assertEquals(setOf(StoreProblem.NOT_SAVING), store.problems.value)
        other.endTransaction()
        other.close()
        store.tidy()
        val after = reopen(store)
        assertEquals(listOf("s1", "s0"), after.recaps.value.map { it.id })
        assertEquals(500L to 1, after.recaps.value.first().insights.yen())
    }

    /** 別の接続が書いたままにして、書けない状態を作る。 */
    private inline fun whileNothingCanBeWritten(block: () -> Unit) {
        SQLiteDatabase.openDatabase(File(directory, "history.db").path, null, SQLiteDatabase.OPEN_READWRITE).use { other ->
            other.beginTransaction()
            block()
            other.endTransaction()
        }
    }

    @Test
    fun aRecapWrittenLateDoesNotBringBackWhatSigningOutErased() = runTest {
        val store = open()
        store.finished("s0", T0 - 1, "broadcast00")
        val record = store.begin(start())
        record.chat(listOf(superChat(1)))
        // 空きが少なく、足せないが、消すことはできる。
        val other = SQLiteDatabase.openDatabase(File(directory, "history.db").path, null, SQLiteDatabase.OPEN_READWRITE)
        other.execSQL("CREATE TRIGGER full BEFORE INSERT ON support_event BEGIN SELECT RAISE(ABORT, '見本'); END")
        record.finish(recap(leftOpen = "broadcast01"))
        assertTrue(store.forgetAccount())
        other.execSQL("DROP TRIGGER full")
        other.close()
        store.tidy()
        assertEquals(0, count("youtube_broadcast") + count("support_event"))
        val after = reopen(store)
        assertEquals(listOf("s1", "s0"), after.recaps.value.map { it.id }, "端末で測った分は残る")
        assertEquals(listOf("", ""), after.recaps.value.map { it.title })
        after.close()
        assertEquals(emptyList(), leftIn(directory, "朝の散歩", "送った人1", "ひとこと1"))
    }

    @Test
    fun whatCouldNotBeErasedIsHiddenAndErasedLater() = runTest {
        val store = open()
        store.begin(start(broadcast = null)).run {
            watch(PublicLive("publicVideo", "公開の題", "chat"))
            chat(listOf(text(5)))
            finish(recap())
        }
        assertEquals("公開の題", store.recaps.value.single().title)
        whileNothingCanBeWritten {
            assertFalse(store.forgetYouTube())
            assertEquals("", store.recaps.value.single().title)
        }
        // 開き直しても、印が残っていれば消す。あとからのログアウトで「ログインなしで読んだ分も」を弱めない。
        assertTrue(store.forgetAccount())
        assertEquals(0, count("youtube_broadcast"))
        assertEquals(emptyList(), directory.list().orEmpty().filter { "forget" in it })
    }

    @Test
    fun aFileLeftBeforeItsTablesWereMadeCanStillBeUsed() = runTest {
        directory.mkdirs()
        // OS は、表を作る前に版を書く。そこで落ちた残り。
        SQLiteDatabase.openOrCreateDatabase(File(directory, "history.db"), null).use { it.version = 1 }
        val store = open()
        store.finished()
        assertEquals(emptySet(), store.problems.value)
        assertEquals("朝の散歩", reopen(store).recaps.value.single().title)
    }

    @Test
    fun aBrokenFileSetAsideWhileTheClockWasAheadIsNotKept() = runTest {
        directory.mkdirs()
        now = System.currentTimeMillis()
        val aside = File(directory, "history.db.broken-1").apply { writeText("名前") }
        aside.setLastModified(now + 100 * DAY)
        open().tidy()
        assertFalse(aside.exists())
    }

    private fun count(table: String): Int =
        SQLiteDatabase.openDatabase(File(directory, "history.db").path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
            db.rawQuery("SELECT count(*) FROM $table", null).use { if (it.moveToFirst()) it.getInt(0) else -1 }
        }
}
