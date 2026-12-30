package app.livecaster.core.profile

import app.livecaster.core.control.QualityTarget
import kotlinx.coroutines.test.runTest
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import kotlin.test.assertEquals

class FileProfileStoreTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val file get() = File(folder.root, "nested/profile.json")
    private val sample = StreamProfile(outcomes = listOf(SessionOutcome(1, 600, QualityTarget())))

    @Test
    fun 書いたものが読め_途中のファイルを残さない() = runTest {
        val store = FileProfileStore(file)
        assertEquals(StreamProfile(), store.load())
        store.save(sample)
        assertEquals(sample, FileProfileStore(file).load())
        assertEquals(listOf("profile.json"), file.parentFile.list()?.toList())
    }

    @Test
    fun 壊れた保存でも_初期状態で始められる() = runTest {
        file.parentFile.mkdirs()
        for (text in listOf("", "{", "[]", """{"version":99}""", """{"outcomes":[{"durationSec":"x"}]}""")) {
            file.writeText(text)
            assertEquals(StreamProfile(), FileProfileStore(file).load(), text)
        }
    }

    @Test
    fun 初期化しても_提案を切った設定は残る() = runTest {
        val store = FileProfileStore(file)
        store.save(sample.copy(enabled = false))
        store.reset()
        assertEquals(StreamProfile(enabled = false), store.load())
    }
}
