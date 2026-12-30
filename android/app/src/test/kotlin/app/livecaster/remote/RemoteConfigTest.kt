package app.livecaster.remote

import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.REMOTE_CONTEXT
import app.livecaster.core.remote.Feature
import java.io.IOException
import java.security.MessageDigest
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.runTest
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class RemoteConfigTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val tags = mutableListOf<String?>()
    private var answer: () -> Fetched = { throw IOException("圏外") }

    private fun repository(url: String = "https://example.invalid/c.json") =
        RemoteConfigRepository(url, folder.root, REMOTE_CONTEXT, { _, etag, _ -> tags += etag; answer() })

    private fun fresh(json: String, etag: String? = null) = Fetched.Fresh(json.encodeToByteArray(), etag)

    @Test
    fun withoutAnAddressItNeverConnects() = runTest {
        val repository = repository(url = "")
        repository.refresh()
        repository.loadSaved()
        assertTrue(tags.isEmpty())
        assertEquals(RemoteConfig(), repository.config.value)
    }

    @Test
    fun offlineKeepsWhatWasFetchedBefore() = runTest {
        answer = { fresh("""{"version":1,"disable":[{"feature":"BEAUTY"}]}""", "e1") }
        repository().refresh()
        val next = repository()
        next.loadSaved()
        assertFalse(next.config.value.isOn(Feature.BEAUTY))
        answer = { throw IOException() }
        next.refresh()
        assertFalse(next.config.value.isOn(Feature.BEAUTY))
        assertTrue(next.config.value.isOn(Feature.CHAT))
        assertEquals("e1", tags.last())
    }

    @Test
    fun ignoresBrokenContentAndOtherVersions() = runTest {
        val repository = repository()
        for (json in listOf("<html>", "{}{", """{"version":2,"disable":[{"feature":"CHAT"}]}""")) {
            answer = { fresh(json) }
            repository.refresh()
            assertEquals(RemoteConfig(), repository.config.value)
        }
    }

    @Test
    fun aMistakeInTheNoticesDoesNotHideAStopOrder() = runTest {
        answer = { fresh("""{"version":1,"disable":[{"feature":"WIDGET"}],"notices":"壊れた書き方"}""") }
        val repository = repository()
        repository.refresh()
        assertFalse(repository.config.value.isOn(Feature.WIDGET))
        assertTrue(repository.config.value.notices.isEmpty())
    }

    @Test
    fun 同じ印のお知らせは1つにまとめる() = runTest {
        val notice = """{"id":"a","date":"2027-01-05","title":"題"}"""
        answer = { fresh("""{"version":1,"notices":[$notice,$notice]}""") }
        val repository = repository()
        repository.refresh()
        assertEquals(1, repository.config.value.notices.size)
    }

    @Test
    fun savedConditionsAreReadAgainAfterAnUpdate() = runTest {
        answer = { fresh("""{"version":1,"disable":[{"feature":"BEAUTY","maxAppVersion":"1.4.0"}]}""") }
        val old = repository()
        old.refresh()
        assertFalse(old.config.value.isOn(Feature.BEAUTY))
        val updated = RemoteConfigRepository("https://example.invalid/c.json", folder.root, REMOTE_CONTEXT.copy(appVersion = "1.4.1"), { _, _, _ -> throw IOException() })
        updated.loadSaved()
        assertTrue(updated.config.value.isOn(Feature.BEAUTY))
    }

    @Test
    fun leavesPresetsBuiltInWhenNotGiven() = runTest {
        answer = { fresh("""{"version":1}""") }
        val repository = repository()
        repository.refresh()
        assertEquals(RemoteConfig.BUILT_IN_PRESETS, repository.config.value.presets)
    }

    @Test
    fun usesAMaterialOnlyWhenItsContentMatches() = runTest {
        val body = "png".encodeToByteArray()
        val sha = MessageDigest.getInstance("SHA-256").digest(body).joinToString("") { "%02x".format(it) }
        answer = { Fetched.Fresh(body, null) }
        val repository = repository()
        assertContentEquals(body, repository.material(Material("a", "星", "https://example.invalid/a.png", sha))?.readBytes())
        assertNull(repository.material(Material("b", "星", "https://example.invalid/b.png", "0".repeat(64))))
        // ファイル名に使うので、決まった形だけを受け取る。
        assertNull(repository.material(Material("c", "星", "https://example.invalid/c.png", "../../evil")))
    }
}
