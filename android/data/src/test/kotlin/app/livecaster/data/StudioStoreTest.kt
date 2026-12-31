package app.livecaster.data

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import androidx.test.core.app.ApplicationProvider
import app.livecaster.core.scene.FileSceneStore
import app.livecaster.core.scene.Frame
import app.livecaster.core.scene.Layer
import app.livecaster.core.scene.Opening
import app.livecaster.core.scene.Orientation
import app.livecaster.core.scene.Scene
import app.livecaster.core.scene.SceneCodec
import app.livecaster.core.scene.SceneCollection
import app.livecaster.store.SecretStore
import java.io.File
import java.io.IOException
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class StudioStoreTest {
    @get:Rule
    val folder = TemporaryFolder()
    private val key = JvmKey()
    private val secretFile get() = File(folder.root, "secrets.bin")
    private val secrets get() = SecretStore(secretFile, key)
    private val copy get() = File(folder.root, "scenes.json")

    private fun TestScope.open() =
        StudioStore(ApplicationProvider.getApplicationContext<Context>(), folder.root, secrets, StandardTestDispatcher(testScheduler)) { T0 }

    private suspend fun TestScope.reopen(store: StudioStore): StudioStore {
        store.close()
        return open()
    }

    private val url = "https://widget.example/box?token=TOKEN-1234"
    private val scenes = SceneCollection(
        activeSceneId = "b",
        scenes = listOf(
            Scene("a", "雑談", layers = listOf(Layer.Widget("w1", Frame.FULL, url = url), Layer.Image("i1", Frame.FULL, assetId = "one.png"))),
            Scene("b", "外", orientation = Orientation.LANDSCAPE),
        ),
        opening = Opening("a", 12_000),
    )
    private val image = StoredAsset("one.png", "IMAGE", "ロゴ", 10, T0)

    @Test
    fun scenesComeBackAndTheUrlIsOnlyInTheVault() = runTest {
        val store = open()
        assertEquals(FileSceneStore.defaultScenes(), store.load())
        store.save(scenes)
        val after = reopen(store)
        assertEquals(scenes, after.load())
        after.close()
        assertEquals(emptyList(), leftIn(folder.root, "TOKEN-1234"))
    }

    @Test
    fun theOldFileIsTakenOverAndItsPlainUrlDisappears() = runTest {
        copy.writeText(SceneCodec.encode(scenes))
        val store = open()
        assertEquals(scenes, store.load())
        assertEquals(scenes, reopen(store).load())
        store.close()
        assertEquals(emptyList(), leftIn(folder.root, "TOKEN-1234"))
    }

    @Test
    fun aPlainUrlLeftByACrashIsRemovedOnTheNextStart() = runTest {
        val store = open()
        store.load()
        store.save(scenes)
        // データベースに入ったあと、控えを書き直す前に落ちた。
        copy.writeText(SceneCodec.encode(scenes))
        val after = reopen(store)
        assertEquals(scenes, after.load())
        after.close()
        assertEquals(emptyList(), leftIn(folder.root, "TOKEN-1234"))
    }

    @Test
    fun aPlainUrlInAnUnreadableCopyFromAnOldVersionIsRemoved() = runTest {
        val store = open()
        store.load()
        store.save(scenes)
        File(folder.root, "scenes.json.unreadable-1").writeText(SceneCodec.encode(scenes))
        val after = reopen(store)
        assertEquals(scenes, after.load())
        after.close()
        assertEquals(emptyList(), leftIn(folder.root, "TOKEN-1234"))
    }

    @Test
    fun scenesWithoutWidgetsAreSavedEvenWhenTheVaultIsUnavailable() = runTest {
        // 読めない置き場は、一時的に解けない保管と同じに扱う。
        secretFile.mkdirs()
        val store = open()
        val plain = SceneCollection(activeSceneId = "b", scenes = listOf(Scene("b", "外")))
        store.save(plain)
        assertFailsWith<IOException> { store.save(scenes) }
        assertEquals(plain, reopen(store).load())
    }

    @Test
    fun aBrokenDatabaseIsRestoredFromTheCopy() = runTest {
        val store = open()
        store.load()
        store.save(scenes)
        store.close()
        File(folder.root, "studio.db").writeBytes(ByteArray(8192) { (it * 31).toByte() })
        File(folder.root, "studio.db-wal").delete()
        val after = open()
        assertEquals(scenes, after.load())
        assertEquals(setOf(StoreProblem.REPLACED), after.problems.value)
        assertEquals(scenes, reopen(after).load())
    }

    @Test
    fun aDatabaseFromANewerVersionIsNotOverwritten() = runTest {
        SQLiteDatabase.openOrCreateDatabase(File(folder.root, "studio.db"), null).use { it.version = 9 }
        val store = open()
        assertEquals(FileSceneStore.defaultScenes(), store.load())
        assertFailsWith<IOException> { store.save(scenes) }
        assertEquals(setOf(StoreProblem.NEWER), store.problems.value)
    }

    @Test
    fun aLostKeyKeepsTheFrameOfTheWidget() = runTest {
        val store = open()
        store.load()
        store.save(scenes)
        store.close()
        key.lose()
        val after = open()
        val read = after.load()
        assertEquals(StudioStore.LOCKED_URL, (read.scenes.first().layers.first() as Layer.Widget).url)
        assertEquals(scenes.scenes.map { it.name }, read.scenes.map { it.name })
        after.save(read.copy(activeSceneId = "a"))
        assertEquals("a", reopen(after).load().activeSceneId)
    }

    @Test
    fun theVaultForgetsUrlsThatAreNoLongerUsed() = runTest {
        val store = open()
        store.load()
        store.save(scenes)
        assertEquals(1, secrets.names().size)
        store.save(scenes.copy(scenes = scenes.scenes.drop(1), opening = null))
        assertEquals(emptySet(), secrets.names())
        assertEquals(listOf("b"), reopen(store).load().scenes.map { it.id })
    }

    @Test
    fun assetsFollowTheFiles() = runTest {
        val store = open()
        store.load()
        store.save(scenes)
        assertEquals(listOf(image), store.matchAssets(listOf(image)))
        assertFalse(store.removeAsset("one.png"), "場面で使っているあいだは消せない")
        store.useStandbyImage("one.png")
        val after = reopen(store)
        assertEquals(listOf(image), after.matchAssets(listOf(image.copy(title = ""))), "名前は控えの方を使う")
        after.save(scenes.copy(scenes = scenes.scenes.drop(1), opening = null))
        assertTrue(after.removeAsset("one.png"))

        assertTrue(after.addAsset(image))
        after.useStandbyImage("one.png")
        after.useStandbyImage("missing.png")
        assertEquals(emptyList(), after.matchAssets(emptyList()), "ファイルが失われた行は消す")
        assertEquals(emptySet(), after.problems.value)
    }
}
