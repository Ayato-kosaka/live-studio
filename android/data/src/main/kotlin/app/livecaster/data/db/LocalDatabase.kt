package app.livecaster.data.db

import android.database.SQLException
import android.database.sqlite.SQLiteConstraintException
import android.util.Log
import androidx.room3.RoomDatabase
import androidx.room3.immediateTransaction
import androidx.room3.useWriterConnection
import app.livecaster.data.StoreProblem
import java.io.File
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * データベース1つと、その書く係1本。読み書きは [use] を通って1つずつ、[io] で動く。
 *
 * 書けない・壊れているときも例外を出さず、null を返して [problems] で知らせる。最初に使うときに開く。
 */
internal class LocalDatabase<T : RoomDatabase>(
    private val file: File,
    private val io: CoroutineDispatcher,
    private val open: suspend (File) -> Opened<T>,
    /** 開いた直後に1回だけ。中で [transaction] を使う。 */
    private val opened: suspend LocalDatabase<T>.(T) -> Unit = {},
) {
    private val mutex = Mutex()
    private var database: T? = null

    /** 使っている途中で壊れた。作り直すのは、次にアプリを開いたとき。 */
    private var isBroken = false
    private val reported = MutableStateFlow<Set<StoreProblem>>(emptySet())
    val problems: StateFlow<Set<StoreProblem>> = reported.asStateFlow()

    /** 1つの取引で読み書きする。できなければ null で、何も変わっていない。途中でやめると、書けたかが分からなくなるので、やめさせない。 */
    suspend fun <R : Any> use(block: suspend (T) -> R): R? = locked { opened()?.let { transaction(it, block) } }

    suspend fun <R : Any> transaction(database: T, block: suspend (T) -> R): R? = attempt {
        database.useWriterConnection { it.immediateTransaction { block(database) } }
    }

    /** 消した内容は、まとめて書く前の控え（WAL）にも残っている。空にする。 */
    suspend fun emptyLog() {
        locked {
            val opened = database ?: return@locked null
            attempt { opened.useWriterConnection { connection -> connection.usePrepared("PRAGMA wal_checkpoint(TRUNCATE)") { it.step() } } }
        }
    }

    /** ほかの仕事が終わってから閉じる。試験で、アプリが落ちたことにするときに使う。 */
    suspend fun close() {
        locked {
            database?.close()
            database = null
        }
    }

    private suspend fun <R> locked(body: suspend () -> R): R = withContext(NonCancellable) { mutex.withLock { withContext(io) { body() } } }

    private suspend fun opened(): T? {
        if (isBroken) return null
        database?.let { return it }
        file.absoluteFile.parentFile?.mkdirs()
        return when (val result = open(file)) {
            is Opened.Ready -> {
                if (result.replaced) report(StoreProblem.REPLACED)
                database = result.database
                opened(result.database)
                result.database
            }
            Opened.Newer -> null.also { report(StoreProblem.NEWER) }
            Opened.Unavailable -> null.also { report(StoreProblem.NOT_SAVING) }
        }
    }

    private suspend fun <R : Any> attempt(body: suspend () -> R): R? = try {
        body()
    } catch (e: SQLiteConstraintException) {
        // 関係の決まりに合わない。空きが無いのとは違うので、知らせるかは呼ぶ側が決める。
        Log.w(TAG, "関係の合わない書き込み: ${e.message}")
        null
    } catch (e: SQLException) {
        Log.w(TAG, "書けない: ${e.javaClass.simpleName}")
        if (e.isCorruption()) {
            isBroken = true
            markBroken(file)
        }
        report(StoreProblem.NOT_SAVING)
        null
    }

    private fun report(problem: StoreProblem) = reported.update { it + problem }

    private companion object {
        const val TAG = "LocalDatabase"
    }
}
