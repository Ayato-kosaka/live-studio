package app.livecaster.data

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.livecaster.core.LiveCasterJson
import app.livecaster.core.metrics.InsightPoint
import app.livecaster.core.metrics.SessionInsights
import app.livecaster.core.scene.Orientation
import app.livecaster.store.Destination
import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.encodeToJsonElement
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** 前の版が残した JSON を、失わずに移すか。 */
@RunWith(RobolectricTestRunner::class)
class HistoryImportTest {
    @get:Rule
    val folder = TemporaryFolder()
    private var now = T0 + DAY
    private val recaps get() = File(folder.root, "recaps.json")
    private val openSession get() = File(folder.root, "open-session.json")

    private fun TestScope.open() =
        HistoryStore(ApplicationProvider.getApplicationContext<Context>(), folder.root, File(folder.root, "recordings"), StandardTestDispatcher(testScheduler)) { now }

    private val insights = SessionInsights(
        stepMs = 60_000,
        viewers = listOf(InsightPoint(0, 10), InsightPoint(120_000, 31)),
        chat = listOf(InsightPoint(0, 5), InsightPoint(240_000, 9)),
        likes = 44,
    )
    private val old = OldRecap(
        summary = summary().copy(peakViewers = 31, chatReceived = 14),
        title = "前の版の題",
        watchUrl = "https://www.youtube.com/watch?v=AAAAAAAAAAA",
        recordings = listOf("/old/place/live-1.mp4"),
        recordingInterrupted = true,
        leftOpenBroadcastId = "AAAAAAAAAAA",
        insights = insights,
    )

    private fun write(vararg all: OldRecap) = recaps.writeText(LiveCasterJson.encodeToString(OldRecaps(all.map(LiveCasterJson::encodeToJsonElement))))

    @Test
    fun theTotalsStayTheSame() = runTest {
        write(old, OldRecap(summary("key", T0 - 1)))
        val store = open()
        store.tidy()
        val (saved, key) = store.recaps.value
        assertEquals("前の版の題", saved.title)
        assertEquals(old.watchUrl, saved.watchUrl)
        assertEquals("AAAAAAAAAAA", saved.leftOpenBroadcastId)
        assertEquals(old.summary, saved.summary)
        assertTrue(saved.recordingInterrupted)
        assertEquals(listOf("live-1.mp4"), saved.recordings.map { File(it).name })
        val read = checkNotNull(saved.insights)
        assertEquals(insights, read.copy(chatPeaks = emptyList()))
        assertEquals("" to null, key.title to key.watchUrl)
        assertFalse(recaps.exists(), "移し終えたファイルは消す")
        store.close()

        val again = open()
        again.tidy()
        assertEquals(listOf(saved, key), again.recaps.value, "2回目は何も変わらない")
    }

    @Test
    fun expiredYouTubeDataIsNotCarriedOver() = runTest {
        now = T0 + 29 * DAY
        write(old)
        val store = open()
        store.tidy()
        val saved = store.recaps.value.single()
        assertEquals("" to null, saved.title to saved.watchUrl)
        assertNull(saved.insights)
        assertEquals(old.summary.copy(peakViewers = null, chatReceived = 0), saved.summary)
        store.close()
        assertEquals(emptyList(), leftIn(folder.root, "前の版の題", "AAAAAAAAAAA"))
    }

    @Test
    fun signingOutBeforeTheOldFileWasCarriedOverErasesItToo() = runTest {
        write(old)
        // 消している途中で落ちた。前の版のファイルは、まだ取り込んでいない。
        File(folder.root, "history.db.forget").createNewFile()
        val store = open()
        store.tidy()
        assertEquals("", store.recaps.value.single().title)
        store.close()
        assertEquals(emptyList(), leftIn(folder.root, "前の版の題", "AAAAAAAAAAA"))
    }

    @Test
    fun aCrashInTheMiddleDoesNotLoseOrDoubleAnything() = runTest {
        write(old)
        val first = open()
        first.tidy()
        val expected = first.recaps.value
        first.close()
        // 行を書いたあと、ファイルを消す前に落ちた。
        write(old)
        val second = open()
        second.tidy()
        assertEquals(expected, second.recaps.value)
        assertFalse(recaps.exists())
    }

    @Test
    fun anUnreadableFileIsKeptUnderAnotherName() = runTest {
        now = System.currentTimeMillis()
        recaps.writeText("{ 途中で切れた")
        val store = open()
        store.tidy()
        assertEquals(emptyList(), store.recaps.value)
        assertEquals("{ 途中で切れた", File(folder.root, "recaps.json.unreadable").readText())
        store.begin(start()).finish(recap())
        assertEquals(1, store.recaps.value.size)
        now += 2 * DAY
        store.tidy()
        assertFalse(File(folder.root, "recaps.json.unreadable").exists(), "期限を見られないので、長くは置かない")
    }

    @Test
    fun aBroadcastLeftOpenByTheOldVersionCanContinue() = runTest {
        openSession.writeText(LiveCasterJson.encodeToString(OldOpenSession("s1", T0, Destination.ACCOUNT, Orientation.LANDSCAPE, "AAAAAAAAAAA", "途中の題", insights)))
        val store = open()
        store.tidy()
        val left = checkNotNull(store.interrupted())
        assertEquals("AAAAAAAAAAA" to "途中の題", left.broadcastId to left.title)
        assertEquals(Orientation.LANDSCAPE, left.orientation)
        assertFalse(openSession.exists())
        store.closeInterrupted("s1", summary(), emptyList())
        assertEquals(insights, store.recaps.value.single().insights?.copy(chatPeaks = emptyList()))
    }
}
