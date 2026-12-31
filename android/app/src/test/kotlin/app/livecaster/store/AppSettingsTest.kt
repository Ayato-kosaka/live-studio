package app.livecaster.store

import androidx.datastore.core.CorruptionException
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import app.livecaster.core.youtube.BroadcastSetup
import app.livecaster.core.youtube.Latency
import kotlinx.coroutines.test.runTest
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

@RunWith(AndroidJUnit4::class)
class AppSettingsTest {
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
}
