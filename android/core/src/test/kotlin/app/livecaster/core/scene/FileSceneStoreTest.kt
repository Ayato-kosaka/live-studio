package app.livecaster.core.scene

import kotlinx.coroutines.test.runTest
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

class FileSceneStoreTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val file get() = File(folder.root, "scenes.json")
    private val sample = FileSceneStore.defaultScenes().addScene(Scene(id = "b", name = "二つ目"))

    @Test
    fun まだ無ければ_カメラだけの場面が1つ() = runTest {
        val first = FileSceneStore(file).load()
        assertEquals(listOf<Layer>(Layer.Camera("camera")), first.scenes.single().layers)
        assertEquals(false, file.exists())
    }

    @Test
    fun 書いたものが読める() = runTest {
        FileSceneStore(file).save(sample)
        assertEquals(sample, FileSceneStore(file).load())
    }

    @Test
    fun 読めない保存は別名で残し_重なっても上書きしない() = runTest {
        for ((i, text) in listOf("こわれた", """{"version":2,"activeSceneId":"a","scenes":[]}""").withIndex()) {
            file.writeText(text)
            val store = FileSceneStore(file)
            assertEquals(FileSceneStore.defaultScenes(), store.load())
            store.save(sample)
            assertEquals(text, File(folder.root, "scenes.json.unreadable-${i + 1}").readText())
            assertEquals(sample, store.load())
        }
    }

    @Test
    fun 決まりを破った場面は書かず_前の保存が残る() = runTest {
        val store = FileSceneStore(file)
        store.save(sample)
        assertFailsWith<SceneFormatException> { store.save(sample.copy(activeSceneId = "無い")) }
        assertEquals(sample, store.load())
    }

    @Test
    fun 書けないときは知らせ_前の保存が残る() = runTest {
        val store = FileSceneStore(file)
        store.save(sample)
        // 途中のファイルと同じ名前のフォルダーがあると、書き始められない。
        File(folder.root, "scenes.json.tmp").mkdir()
        assertFailsWith<IOException> { store.save(FileSceneStore.defaultScenes()) }
        assertEquals(sample, store.load())
    }
}
