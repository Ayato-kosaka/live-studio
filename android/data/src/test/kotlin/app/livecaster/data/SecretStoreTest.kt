package app.livecaster.data

import app.livecaster.store.SecretKeySource
import app.livecaster.store.SecretStore
import java.io.File
import java.security.ProviderException
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class SecretStoreTest {
    @get:Rule
    val folder = TemporaryFolder()
    private val key = JvmKey()
    private val file get() = File(folder.root, "secrets.bin")

    @Test
    fun valuesComeBackAndAreNotReadable() {
        val store = SecretStore(file, key)
        assertTrue(store.change(mapOf(SecretStore.CAMERA_KEY to "camera-key", SecretStore.ACCOUNT to "someone@example.com")))
        val after = SecretStore(file, key).apply { load() }
        assertEquals("camera-key", after.externalCameraKey.value)
        assertEquals("someone@example.com", after.read(SecretStore.ACCOUNT))
        assertEquals(emptyList(), leftIn(folder.root, "camera-key", "someone@example.com", SecretStore.ACCOUNT))
        assertTrue(after.write(SecretStore.ACCOUNT, null))
        assertNull(SecretStore(file, key).read(SecretStore.ACCOUNT))
        assertTrue(after.write(SecretStore.CAMERA_KEY, null))
        assertFalse(file.exists(), "空になったら、ファイルも残さない")
    }

    @Test
    fun aTemporaryFailureDoesNotEraseWhatIsThere() {
        assertTrue(SecretStore(file, key).write("a", "1"))
        val locked = SecretStore(file, SecretKeySource { throw ProviderException("いまは使えない") })
        assertNull(locked.read("a"))
        assertFalse(locked.write("b", "2"))
        assertEquals("1", SecretStore(file, key).read("a"))
    }

    @Test
    fun aLostKeyStartsOver() {
        assertTrue(SecretStore(file, key).write("a", "1"))
        key.lose()
        val store = SecretStore(file, key)
        assertNull(store.read("a"))
        assertTrue(store.write("a", "2"))
        assertEquals("2", SecretStore(file, key).read("a"))
    }
}
