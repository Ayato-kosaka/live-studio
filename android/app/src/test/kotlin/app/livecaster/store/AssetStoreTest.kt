package app.livecaster.store

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.livecaster.TestApp
import app.livecaster.data.LocalData
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Test
import org.junit.runner.RunWith

/** 素材の取り込みと一覧（F-36）。 */
@RunWith(AndroidJUnit4::class)
class AssetStoreTest {
    private val directory: File = Files.createTempDirectory("assets").toFile()
    private val source: File = Files.createTempDirectory("photos").toFile()
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val database: File = Files.createTempDirectory("db").toFile()
    private val store = open()

    private fun open(): AssetStore =
        AssetStore(context, directory, LocalData(context, database, File(database, "recordings"), TestApp.KEY).studio, Dispatchers.Unconfined)

    private fun file(name: String, body: ByteArray) = Uri.fromFile(File(source, name).apply { writeBytes(body) })

    private fun picture(width: Int, height: Int): ByteArray = ByteArrayOutputStream().also {
        Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).apply { eraseColor(0xFF336699.toInt()) }.compress(Bitmap.CompressFormat.PNG, 100, it)
    }.toByteArray()

    private val gif = checkNotNull(javaClass.getResource("/animated/moving.gif")).readBytes()

    private fun done(result: ImportResult) = assertIs<ImportResult.Done>(result)

    @Test
    fun largePicturesAreShrunkToTheScreen() = runBlocking {
        val id = done(store.importImage(file("山.png", picture(4_000, 1_000)))).id
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(store.file(id)!!.path, bounds)
        assertEquals(1920 to 480, bounds.outWidth to bounds.outHeight)
        assertEquals(AssetKind.IMAGE, store.assets.value.single().kind)
    }

    @Test
    fun movingPicturesAreKeptAsTheyAre() = runBlocking {
        val result = done(store.importImage(file("動く.gif", gif)))
        assertContentEquals(gif, store.file(result.id)!!.readBytes())
        assertEquals(false, result.stilled)
        assertEquals(AssetKind.MOTION, store.assets.value.single().kind)
    }

    @Test
    fun brokenAndEmptyFilesAreRefusedAndLeaveNothing() = runBlocking {
        assertIs<ImportResult.Failed>(store.importImage(file("壊れた.png", ByteArray(100) { it.toByte() })))
        assertIs<ImportResult.Failed>(store.importVideo(file("空.mp4", ByteArray(0))))
        assertIs<ImportResult.Failed>(store.importSound(Uri.fromFile(File(source, "無い.mp3"))))
        assertTrue(directory.listFiles().orEmpty().none { !it.name.startsWith(".") })
        assertTrue(store.assets.value.isEmpty())
    }

    @Test
    fun tooLongSoundIsRefused() = runBlocking {
        val uri = file("長い.mp3", ByteArray(2_000))
        assertEquals(ImportFailure.TOO_LARGE, assertIs<ImportResult.Failed>(store.importSound(uri, maxBytes = 1_999)).cause)
        done(store.importSound(uri, maxBytes = 2_000))
        Unit
    }

    @Test
    fun listSurvivesARestartAndUnusedAssetsAreKept() = runBlocking {
        val sound = done(store.importSound(file("曲.mp3", ByteArray(10) { 1 }))).id
        File(directory, "half.tmp").writeBytes(ByteArray(5))
        // 名前を控える前の版が残したファイル。
        File(directory, "old.png").writeBytes(picture(10, 10))
        // 名前を1つのファイルに控えていた版が残したもの。
        File(directory, "named.png").writeBytes(picture(10, 10))
        File(directory, ".titles.json").writeText("""{"named.png": "旅の写真"}""")
        val again = open()
        again.load()
        assertEquals(mapOf(sound to "曲", "old.png" to "", "named.png" to "旅の写真"), again.assets.value.associate { it.id to it.title })
        assertFalse(File(directory, ".titles.json").exists())
        assertTrue(directory.listFiles().orEmpty().none { it.extension == "tmp" })

        again.remove(sound)
        assertNull(again.file(sound))
        assertEquals(setOf("old.png", "named.png"), again.assets.value.map { it.id }.toSet())
        assertNotNull(again.file("old.png"))
        Unit
    }

    @Test
    fun namesCannotLeaveTheFolder() {
        File(directory.parentFile, "outside").writeText("x")
        assertNull(store.file("../outside"))
        assertNull(store.file(".titles.json"))
    }
}
