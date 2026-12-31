package app.livecaster.data

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import androidx.test.core.app.ApplicationProvider
import app.livecaster.core.testdata.TestData
import app.livecaster.data.db.HistoryDatabase
import app.livecaster.data.db.Opened
import app.livecaster.data.db.StudioDatabase
import java.io.File
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** Room が作る表が、両 OS で共有する作成の文（`testdata/db/`）と同じか。 */
@RunWith(RobolectricTestRunner::class)
class SchemaTest {
    @get:Rule
    val folder = TemporaryFolder()
    private val context = ApplicationProvider.getApplicationContext<Context>()

    @Test
    fun historyIsTheSharedSchema() = compare("history", 8) { file -> assertIs<Opened.Ready<HistoryDatabase>>(openHistory(context, file, Dispatchers.IO)).database.close() }

    @Test
    fun studioIsTheSharedSchema() = compare("studio", 6) { file -> assertIs<Opened.Ready<StudioDatabase>>(openStudio(context, file, Dispatchers.IO)).database.close() }

    private fun compare(name: String, tables: Int, create: suspend (File) -> Unit) {
        val made = File(folder.root, "$name.db")
        runBlocking { create(made) }
        val shared = SQLiteDatabase.create(null)
        TestData.text("db/$name.sql").split(";").map { part -> part.lines().filterNot { it.trimStart().startsWith("--") }.joinToString("\n").trim() }
            .filter(String::isNotEmpty).forEach(shared::execSQL)
        val expected = describe(shared)
        assertEquals(tables, expected.size)
        val actual = SQLiteDatabase.openDatabase(made.path, null, SQLiteDatabase.OPEN_READONLY).use(::describe)
        assertEquals(expected.keys, actual.keys)
        expected.forEach { (table, shape) -> assertEquals(shape, actual[table], table) }
        assertTrue(expected.values.any { shape -> "fk" in shape.joinToString() }, "外部キーも比べている")
    }

    /** 表ごとに、列・外部キー・索引。並び順の違いは、意味が無いので数えない。列の順は比べる。 */
    private fun describe(db: SQLiteDatabase): Map<String, List<String>> = rows(db, "SELECT name FROM sqlite_master WHERE type='table'")
        .map { it.values.single().orEmpty() }
        .filter { it != "android_metadata" && it != "room_master_table" && !it.startsWith("sqlite_") }
        .sorted()
        .associateWith { table ->
            // 主キーに使われる見えない索引（pk）と、名前を付けた索引の両方。
            val indices = rows(db, "PRAGMA index_list(`$table`)").map { index ->
                val columns = rows(db, "PRAGMA index_info(`${index["name"]}`)").joinToString { it["name"].orEmpty() }
                val name = index["name"].takeUnless { it!!.startsWith("sqlite_autoindex") }
                "index $name unique=${index["unique"]} partial=${index["partial"]} ($columns)"
            }.sorted()
            val columns = rows(db, "PRAGMA table_info(`$table`)").map { "column ${it - "cid"}" }
            val keys = rows(db, "PRAGMA foreign_key_list(`$table`)").map { "fk ${it - "id"}" }.sorted()
            columns + keys + indices
        }

    private fun rows(db: SQLiteDatabase, sql: String): List<Map<String, String?>> = db.rawQuery(sql, null).use { cursor ->
        buildList { while (cursor.moveToNext()) add(cursor.columnNames.withIndex().associate { (i, name) -> name to cursor.getString(i) }) }
    }
}
