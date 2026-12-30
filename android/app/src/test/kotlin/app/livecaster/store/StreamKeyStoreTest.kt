package app.livecaster.store

import app.livecaster.core.youtube.Secret
import kotlinx.coroutines.test.runTest
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.security.KeyStoreException
import javax.crypto.KeyGenerator
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 暗号の形と、読めないときのふるまい。Keystore そのものは実機の試験で確かめる。 */
class StreamKeyStoreTest {
    @get:Rule
    val folder = TemporaryFolder()

    private fun newKey() = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()

    private val file get() = File(folder.root, "stream-key")

    @Test
    fun keepsTheKeyEncrypted() = runTest {
        val secret = newKey()
        assertTrue(StreamKeyStore(file, { secret }).save(Secret("abcd-efgh-1234")))
        assertFalse(file.readBytes().decodeToString().contains("abcd"))
        val reopened = StreamKeyStore(file, { secret })
        assertTrue(reopened.hasKey.value)
        assertEquals("abcd-efgh-1234", reopened.load()?.value)
    }

    @Test
    fun neverWritesTheSameBytesTwice() = runTest {
        val secret = newKey()
        val store = StreamKeyStore(file, { secret })
        store.save(Secret("abcd-efgh-1234"))
        val first = file.readBytes()
        store.save(Secret("abcd-efgh-1234"))
        assertFalse(first.contentEquals(file.readBytes()))
    }

    @Test
    fun asksAgainWhenTheKeyIsLost() = runTest {
        val first = newKey()
        val second = newKey()
        StreamKeyStore(file, { first }).save(Secret("abcd-efgh-1234"))
        val store = StreamKeyStore(file, { second })
        assertNull(store.load())
        assertFalse(store.hasKey.value)
        assertFalse(file.exists())
    }

    @Test
    fun keepsTheFileWhenTheKeystoreFailsForAMoment() = runTest {
        val secret = newKey()
        StreamKeyStore(file, { secret }).save(Secret("abcd-efgh-1234"))
        val before = file.readBytes()
        assertNull(StreamKeyStore(file, { throw KeyStoreException("busy") }).load())
        assertContentEquals(before, file.readBytes())
        assertEquals("abcd-efgh-1234", StreamKeyStore(file, { secret }).load()?.value)
    }

    @Test
    fun survivesATruncatedFile() = runTest {
        val secret = newKey()
        for (bytes in listOf(byteArrayOf(), byteArrayOf(12), byteArrayOf(12, 1, 2, 3))) {
            file.writeBytes(bytes)
            assertNull(StreamKeyStore(file, { secret }).load())
        }
    }

    @Test
    fun acceptsOnlyWhatLooksLikeAKey() {
        assertEquals("abcd-efgh-1234", StreamKeyStore.normalize("  abcd-efgh-1234\n")?.value)
        assertNull(StreamKeyStore.normalize("rtmp://a.rtmp.youtube.com/live2"))
        assertNull(StreamKeyStore.normalize("abcd efgh 1234"))
        assertNull(StreamKeyStore.normalize("ａｂｃｄ-1234-5678"))
        assertNull(StreamKeyStore.normalize(""))
    }
}
