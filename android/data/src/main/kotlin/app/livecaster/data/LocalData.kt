package app.livecaster.data

import android.content.Context
import app.livecaster.store.SecretKeySource
import app.livecaster.store.SecretStore
import java.io.File
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers

/**
 * 端末の中の保存。書く係がデータベースごとに1本なので、アプリに1つだけ作る。作るだけでは、ファイルに触らない。
 * [directory] は、クラウドの控えと機種変更の対象外の場所。
 */
class LocalData(
    context: Context,
    directory: File,
    recordings: File,
    keySource: SecretKeySource,
    io: CoroutineDispatcher = Dispatchers.IO,
    epochMs: () -> Long = System::currentTimeMillis,
) {
    val secrets = SecretStore(File(directory, "secrets"), keySource)
    val studio = StudioStore(context, directory, secrets, io, epochMs)
    val history = HistoryStore(context, directory, recordings, io, epochMs)
}
