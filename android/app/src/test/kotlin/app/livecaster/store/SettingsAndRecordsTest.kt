package app.livecaster.store

import androidx.datastore.core.CorruptionException
import app.livecaster.core.control.QualityTarget
import app.livecaster.core.control.Resolution
import kotlinx.coroutines.test.runTest
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

class SettingsAndRecordsTest {
    private suspend fun read(text: String) = AppSettingsSerializer.readFrom(ByteArrayInputStream(text.encodeToByteArray()))

    @Test
    fun settingsSurviveARoundTrip() = runTest {
        val settings = AppSettings(quality = QualityTarget(Resolution.P720, 60, 6_000), autoRecord = true, readNotices = setOf("a"))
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
