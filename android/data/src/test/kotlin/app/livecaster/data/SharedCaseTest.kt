package app.livecaster.data

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import androidx.test.core.app.ApplicationProvider
import app.livecaster.core.LiveCasterJson
import app.livecaster.core.chat.ChatEvent
import app.livecaster.core.metrics.InsightsRecorder
import app.livecaster.core.metrics.MetricSample
import app.livecaster.core.scene.SceneCodec
import app.livecaster.core.testdata.Expect
import app.livecaster.core.testdata.TestData
import app.livecaster.store.SecretStore
import java.io.File
import java.nio.file.Files
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** `testdata/db/` の見本。iPhone と同じ行になること。 */
@RunWith(RobolectricTestRunner::class)
class SharedCaseTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private var now = T0

    private fun TestScope.history(directory: File) =
        HistoryStore(context, directory, File(directory, "recordings"), StandardTestDispatcher(testScheduler)) { now }

    private fun cases(dir: String, run: suspend TestScope.(File, JsonObject) -> List<String>) {
        val failures = TestData.files("db/$dir").flatMap { file ->
            val directory = Files.createTempDirectory("db").toFile()
            var found = emptyList<String>()
            try {
                runTest { found = run(directory, TestData.strictJson.parseToJsonElement(file.readText()).jsonObject) }
            } finally {
                directory.deleteRecursively()
            }
            found.map { "${file.name}: $it" }
        }
        assertEquals(emptyList(), failures)
    }

    @Test
    fun support() = cases("support") { directory, case ->
        val broadcast = case.text("broadcastId")
        now = 1_798_452_000_000
        val store = history(directory)
        store.tidy()
        suspend fun begin(id: String) = store.begin(start(id, now, broadcast(broadcast))).also { assertTrue(it.flush()) }
        var record = begin(case.text("sessionId"))
        for (step in case.getValue("steps").jsonArray.map { it.jsonObject }) {
            step["events"]?.let { record.chat(LiveCasterJson.decodeFromJsonElement<List<ChatEvent>>(it)) }
            step["shown"]?.jsonArray?.forEach { shown ->
                val (id, combo) = shown.jsonPrimitive.content.split("#") + ""
                val event = store.earlier(broadcast).support.events.first { it.id == id }
                record.alerted(if (event is ChatEvent.Gift) event.copy(comboCount = combo.toInt()) else event)
            }
            assertTrue(record.flush())
            step["reopenAs"]?.let { record = begin(it.jsonPrimitive.content) }
        }
        val earlier = store.earlier(broadcast)
        val since = case.long("sinceMs")
        val totals = InsightsRecorder(0).also { all -> earlier.support.events.forEach(all::restore) }.snapshot()
        store.close()
        val expected = case.getValue("expect").jsonObject
        val derived = buildJsonObject {
            put("totals", LiveCasterJson.encodeToJsonElement(totals))
            put("list", strings(earlier.support.events.map { it.id }.filter { it !in earlier.support.removedIds }))
            put("toAlert", strings(earlier.waiting.filter { it.publishedAtMs >= since }.map { it.dedupeKey }))
        }
        mismatches(directory, expected - derived.keys) + derived.flatMap { (key, value) -> expected[key]?.let { Expect.mismatches(it, value, key) }.orEmpty() }
    }

    @Test
    fun purge() = cases("purge") { directory, case ->
        now = 1
        history(directory).apply { tidy() }.close()
        insert(File(directory, "history.db"), case.getValue("rows").jsonObject)
        now = case.long("nowMs")
        val store = history(directory)
        when (case.text("action")) {
            "EXPIRE" -> store.tidy()
            "SIGN_OUT" -> assertTrue(store.forgetAccount())
            "FORGET_YOUTUBE" -> assertTrue(store.forgetYouTube())
            else -> error("知らない消し方")
        }
        store.close()
        mismatches(directory, case.getValue("expect").jsonObject)
    }

    @Test
    fun minutes() = cases("minutes") { directory, case ->
        val store = history(directory)
        val record = store.begin(start("s1"))
        LiveCasterJson.decodeFromJsonElement<List<MetricSample>>(case.getValue("samples")).forEach(record::sample)
        record.finish(recap())
        store.close()
        mismatches(directory, case.getValue("expect").jsonObject)
    }

    @Test
    fun imports() = cases("import") { directory, case ->
        now = case.long("nowMs")
        val files = case.getValue("files").jsonObject
        files.forEach { (name, content) -> File(directory, name).writeText(content.toString()) }
        // 2回目に何も増えないことも見る。
        List(2) {
            val store = history(directory)
            store.tidy()
            store.close()
            files.keys.forEach { assertFalse(File(directory, it).exists(), it) }
            mismatches(directory, case.getValue("expect").jsonObject)
        }.flatten()
    }

    @Test
    fun scenes() = cases("studio") { directory, case ->
        val key = JvmKey()
        fun open() = StudioStore(context, directory, SecretStore(File(directory, "secrets"), key), StandardTestDispatcher(testScheduler)) { case.long("nowMs") }
        open().apply { load() }.close()
        insert(File(directory, "studio.db"), case.getValue("rows").jsonObject)
        val store = open()
        val scenes = SceneCodec.decode(case.getValue("scenes").toString())
        store.load()
        store.save(scenes)
        store.close()
        assertEquals(scenes, open().run { load().also { close() } })
        val secrets = case.getValue("secrets").jsonArray.map { it.jsonPrimitive.content }
        leftIn(directory, *secrets.toTypedArray()) + mismatches(directory, case.getValue("expect").jsonObject, "studio.db")
    }

    private fun JsonObject.text(name: String) = getValue(name).jsonPrimitive.content

    private fun JsonObject.long(name: String) = getValue(name).jsonPrimitive.long

    private fun strings(all: List<String>) = JsonArray(all.map(::JsonPrimitive))

    private fun mismatches(directory: File, expected: Map<String, JsonElement>, file: String = "history.db"): List<String> =
        SQLiteDatabase.openDatabase(File(directory, file).path, null, SQLiteDatabase.OPEN_READONLY).use { db ->
            expected.flatMap { (table, rows) -> Expect.mismatches(rows, read(db, table), table) }
        }

    /** 投げ銭だけは送られた順、ほかは主キーの順。 */
    private fun read(db: SQLiteDatabase, table: String): JsonArray {
        val order = if (table == "support_event") "published_at_ms" else "1, 2"
        return db.rawQuery("SELECT * FROM $table ORDER BY $order", null).use { cursor ->
            JsonArray(
                buildList {
                    while (cursor.moveToNext()) add(JsonObject(cursor.columnNames.withIndex().associate { (i, name) -> name to cursor.value(i) }))
                },
            )
        }
    }

    private fun Cursor.value(i: Int): JsonElement = when (getType(i)) {
        Cursor.FIELD_TYPE_NULL -> JsonNull
        Cursor.FIELD_TYPE_INTEGER -> JsonPrimitive(getLong(i))
        Cursor.FIELD_TYPE_FLOAT -> JsonPrimitive(getDouble(i))
        else -> JsonPrimitive(getString(i))
    }

    private fun insert(file: File, tables: JsonObject) = SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READWRITE).use { db ->
        for ((table, rows) in tables) for (row in rows.jsonArray) {
            val values = ContentValues()
            for ((name, value) in row.jsonObject) {
                val simple = value.jsonPrimitive
                when {
                    simple is JsonNull -> values.putNull(name)
                    simple.isString -> values.put(name, simple.content)
                    simple.longOrNull != null -> values.put(name, simple.long)
                    else -> values.put(name, simple.content.toDouble())
                }
            }
            db.insertOrThrow(table, null, values)
        }
    }
}
