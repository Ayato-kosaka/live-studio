package app.livecaster.data.db

import android.content.Context
import android.database.SQLException
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteDatabaseCorruptException
import android.util.Log
import androidx.room3.RoomDatabase
import androidx.room3.executeSQL
import androidx.room3.useWriterConnection
import androidx.sqlite.SQLiteConnection
import androidx.sqlite.SQLiteDriver
import androidx.sqlite.db.SupportSQLiteDatabase
import androidx.sqlite.db.SupportSQLiteOpenHelper
import androidx.sqlite.db.framework.FrameworkSQLiteOpenHelperFactory
import androidx.sqlite.driver.SupportSQLiteConnection
import java.io.File
import java.io.IOException
import kotlinx.coroutines.CoroutineDispatcher

/** 開いた結果。どれでも、配信は続けられる。 */
internal sealed interface Opened<out T> {
    /** [replaced] は、壊れていた前のファイルを退避して、新しく作った。 */
    data class Ready<T>(val database: T, val replaced: Boolean) : Opened<T>

    /** 新しい版のアプリが作ったもの。古い版で書くと壊すので、開かず、消しもしない。 */
    data object Newer : Opened<Nothing>

    /** 空きが無いなどで、いまは開けない。ファイルは残っている。 */
    data object Unavailable : Opened<Nothing>
}

/**
 * [file] のデータベースを開く。壊れていれば `<名前>.broken-1` から番号を付けて退避し、新しく作る。
 *
 * 開く前に版を読むのは、Room が「新しい版で作られた」と「壊れている」を同じ失敗にするため。
 */
internal suspend fun <T : RoomDatabase> openDatabase(context: Context, file: File, version: Int, io: CoroutineDispatcher, builder: () -> RoomDatabase.Builder<T>): Opened<T> {
    var replaced = false
    repeat(2) {
        try {
            if (brokenMark(file).exists()) throw SQLiteDatabaseCorruptException("前に使ったとき、壊れていた")
            if (versionOf(file) > version) return Opened.Newer
            val database = builder()
                .setDriver(KeepingDriver(context))
                .setQueryCoroutineContext(io)
                .addCallback(Finishing)
                .build()
            try {
                // ここで初めて開く。
                database.useWriterConnection { it.executeSQL("PRAGMA user_version") }
                return Opened.Ready(database, replaced)
            } catch (e: Throwable) {
                database.close()
                throw e
            }
        } catch (e: Exception) {
            if (!e.isCorruption()) {
                Log.w(TAG, "開けない: ${e.javaClass.simpleName}")
                if (e is SQLException || e is IOException || e is IllegalStateException) return Opened.Unavailable
                throw e
            }
            try {
                setAside(file)
            } catch (_: IOException) {
                return Opened.Unavailable
            }
            replaced = true
        }
    }
    return Opened.Unavailable
}

/** 使っている途中で壊れていると分かった。次に開くときに退避する（配信中に作り直して止めないため）。 */
internal fun markBroken(file: File) {
    try {
        brokenMark(file).createNewFile()
    } catch (_: IOException) {
        // 空きも無い。次に開いたときに、読めなければ分かる。
    }
}

private fun brokenMark(file: File) = File(file.path + ".broken")

internal fun Throwable.isCorruption(): Boolean = generateSequence(this) { it.cause }.any { it is SQLiteDatabaseCorruptException }

/** 中身を見ずに、作った版だけを読む。無い・表を作る前に落ちた残りなら 0。 */
private fun versionOf(file: File): Int {
    if (!file.exists() || file.length() == 0L) return 0
    // 既定の後始末は、壊れたファイルを黙って消す。
    return SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READWRITE) { }.use { db ->
        // 版を読むだけでは、後ろの壊れに気づかない。表の一覧まで読む。
        val tables = db.rawQuery("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name <> 'android_metadata'", null)
            .use { if (it.moveToFirst()) it.getInt(0) else 0 }
        // OS は、表の無いファイルにも先に版 1 を書く。そこで落ちた残りを版 1 と読むと、二度と開けない。
        if (tables == 0 && db.version == 1) 0 else db.version
    }
}

private fun setAside(file: File) {
    if (file.exists()) {
        val number = generateSequence(1) { it + 1 }.first { !File("${file.path}.broken-$it").exists() }
        val aside = File("${file.path}.broken-$number")
        if (!file.renameTo(aside)) throw IOException("退避できない")
        for (suffix in COMPANIONS) File(file.path + suffix).takeIf(File::exists)?.renameTo(File(aside.path + suffix))
        // 退避した時刻。ここから数えて、1日で消す。
        aside.setLastModified(System.currentTimeMillis())
        // 退避したものには、名前と本文も残っている。置いたままにせず、1つ前までにする。
        file.absoluteFile.parentFile?.listFiles().orEmpty()
            .filter { it.name.startsWith("${file.name}.broken-") && !it.name.startsWith("${file.name}.broken-$number") }
            .forEach(File::delete)
    }
    brokenMark(file).delete()
}

private val COMPANIONS = listOf("-wal", "-shm")
private const val TAG = "LocalDatabase"

/** 消した内容を 0 で上書きする。Room の設定が終わったあとに、いちばん最後の接続へ効かせる。 */
private object Finishing : RoomDatabase.Callback() {
    override suspend fun onOpen(connection: SQLiteConnection) {
        connection.prepare("PRAGMA secure_delete = ON").use { it.step() }
    }
}

/**
 * OS に入っている SQLite を使う。Room に付いてくる `AndroidSQLiteDriver` は、壊れたファイルを見つけると黙って消すので使わない
 * （退避して残すのが、この設計の決まり）。
 */
private class KeepingDriver(private val context: Context) : SQLiteDriver {
    /** Android の SQLite は、書く1本と読む数本を自分で使い分ける。 */
    override val hasConnectionPool: Boolean get() = true

    override fun open(fileName: String): SQLiteConnection {
        val existing = versionOf(File(fileName))
        val callback = object : SupportSQLiteOpenHelper.Callback(maxOf(1, existing)) {
            override fun onConfigure(db: SupportSQLiteDatabase) = db.setForeignKeyConstraintsEnabled(true)

            override fun onCreate(db: SupportSQLiteDatabase) = Unit

            override fun onUpgrade(db: SupportSQLiteDatabase, oldVersion: Int, newVersion: Int) = Unit

            override fun onOpen(db: SupportSQLiteDatabase) {
                // 表を作るのは Room。版が 0 のものを、新しいと見て作る。
                if (existing == 0) db.version = 0
            }

            /** 消さない。[openDatabase] が退避する。 */
            override fun onCorruption(db: SupportSQLiteDatabase) = Unit
        }
        val helper = FrameworkSQLiteOpenHelperFactory().create(
            SupportSQLiteOpenHelper.Configuration.builder(context).name(fileName).callback(callback).build(),
        )
        return SupportSQLiteConnection(helper.writableDatabase)
    }
}
