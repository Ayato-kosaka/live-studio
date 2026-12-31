package app.livecaster.data

import app.livecaster.store.JsonFile
import java.io.File
import java.nio.file.Files
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class JsonFileTest {
    private val target = File(Files.createTempDirectory("json").toFile(), "list.json")
    private val file = JsonFile(target, ListSerializer(String.serializer()), Dispatchers.Unconfined)

    @Test
    fun updatesWhatIsThere() = runTest {
        assertNull(file.read())
        assertTrue(file.update { it.orEmpty() + "a" })
        assertTrue(file.update { it.orEmpty() + "b" })
        assertEquals(listOf("a", "b"), file.read())
        target.writeText("{")
        assertTrue(file.update { it.orEmpty() + "c" }, "形の壊れたものは、作り直す")
        assertEquals(listOf("c"), file.read())
    }

    /** 読み取りの失敗を「空」と取り違えると、前の一覧を消してしまう。 */
    @Test
    fun aFailedReadDoesNotOverwrite() = runTest {
        // 在るのに開けないもの（権限で防ぐと、root で走る試験では読めてしまうので、フォルダーで代える）。
        target.mkdirs()
        var asked = false
        assertFalse(file.update { asked = true; it.orEmpty() + "new" })
        assertFalse(asked)
        assertTrue(target.isDirectory)
    }
}
