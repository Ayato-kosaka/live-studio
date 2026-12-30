package app.livecaster.store

import androidx.datastore.core.CorruptionException
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.metrics.SessionHeader
import app.livecaster.core.metrics.SessionInsights
import app.livecaster.core.metrics.SessionSummary
import app.livecaster.core.youtube.BroadcastSetup
import app.livecaster.core.youtube.Latency
import kotlinx.coroutines.test.runTest
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.nio.file.Files
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull

@RunWith(AndroidJUnit4::class)
class SettingsAndRecordsTest {
    private suspend fun read(text: String) = AppSettingsSerializer.readFrom(ByteArrayInputStream(text.encodeToByteArray()))

    @Test
    fun settingsSurviveARoundTrip() = runTest {
        val settings = AppSettings(quality = QualityTarget(Resolution.P720, 60, 6_000), autoRecord = true, readNotices = setOf("a"), setup = BroadcastSetup("説明", "19", Latency.LOW, dvr = false), thumbnail = "a.jpg")
        val out = ByteArrayOutputStream()
        AppSettingsSerializer.writeTo(settings, out)
        assertEquals(settings, read(out.toString()))
    }

    @Test
    fun missingAndUnknownItemsFallBackToDefaults() = runTest {
        assertEquals(AppSettings(autoRecord = true), read("""{"autoRecord":true,"fromTheFuture":1}"""))
    }

    @Test
    fun brokenSettingsAreReportedAsCorruption() = runTest {
        assertFailsWith<CorruptionException> { read("{") }
    }

    private fun recap(id: String, startedAt: Long) = Recap(
        summary = SessionSummary(
            header = SessionHeader(sessionId = id, startedAtEpochMs = startedAt, deviceModel = "TEST-1", osVersion = "36", appVersion = "1.0"),
            durationMs = 3_600_000,
            sampleCount = 3_600,
            averageKbps = 6_000,
            averageFps = 30f,
            disconnects = 0,
            disconnectedMs = 0,
            droppedByEncoder = 0,
            droppedByNetwork = 0,
            maxBatteryC = null,
            peakViewers = 120,
            chatReceived = 900,
        ),
        title = "朝の散歩",
        insights = SessionInsights(stepMs = 60_000, likes = 3),
    )

    /** YouTube から受け取った数は30日まで。計測の記録はそのまま残る（仕様8章）。 */
    @Test
    fun numbersFromYouTubeAreForgottenAfterThirtyDays() = runTest {
        val directory = Files.createTempDirectory("recaps").toFile()
        val day = 24 * 60 * 60_000L
        val now = 1_798_000_000_000
        RecapStore(directory).apply {
            add(recap("old", now - 31 * day))
            add(recap("new", now - 29 * day))
        }
        val store = RecapStore(directory) { now }
        store.load()
        val (old, new) = listOf("old", "new").map { id -> store.recaps.value.first { it.id == id } }
        assertNull(old.insights)
        assertNull(old.summary.peakViewers)
        assertEquals(0, old.summary.chatReceived)
        assertEquals(6_000, old.summary.averageKbps)
        assertEquals("", old.title)
        assertNull(old.watchUrl)
        assertEquals("朝の散歩", new.title)
        assertNotNull(new.insights)

        store.forgetYouTube()
        assertNull(store.recaps.value.first { it.id == "new" }.insights)
        assertNull(RecapStore(directory) { now }.apply { load() }.recaps.value.first { it.id == "new" }.insights)
    }
}
