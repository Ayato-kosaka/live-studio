package app.livecaster.store

import app.livecaster.core.youtube.Secret
import java.io.File
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * 配信キーの置き場（仕様8章）。暗号化した1ファイルだけに書く。
 * [file] は `noBackupFilesDir` の下に置く（クラウドの控えと機種変更の対象外にするため）。
 */
class StreamKeyStore(
    file: File,
    keySource: SecretKeySource,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    private val sealed = SealedFile(file, keySource)
    private val mutex = Mutex()
    private val saved = MutableStateFlow(sealed.exists)

    /** 保存してあるか。画面はこれだけを見て、中身は出さない。 */
    val hasKey: StateFlow<Boolean> = saved.asStateFlow()

    /**
     * 解けなければ null。もう一度入れてもらう。
     * 壊れている・鍵が失われたと分かるときだけ消す（Keystore の一時的な失敗で、入れた配信キーを失わないように）。
     */
    suspend fun load(): Secret? = mutex.withLock {
        withContext(io) {
            when (val content = sealed.read()) {
                is SealedFile.Content.Opened -> Secret(content.bytes.decodeToString())
                SealedFile.Content.Absent, SealedFile.Content.Unavailable -> null
                SealedFile.Content.Lost -> discard()
            }
        }
    }

    /** 保存できなければ false。 */
    suspend fun save(key: Secret): Boolean = mutex.withLock {
        withContext(io) { sealed.write(key.value.encodeToByteArray()).also { if (it) saved.value = true } }
    }

    suspend fun clear() = mutex.withLock { withContext(io) { discard() } }

    private fun discard(): Secret? {
        sealed.delete()
        saved.value = false
        return null
    }

    companion object {
        /** 貼り付けたときに混ざる空白と改行を落とす。使えない形なら null。 */
        fun normalize(input: String): Secret? {
            val key = input.trim()
            // YouTube のキーは英数字とハイフン。余計な字が混ざったまま送ると、理由の分からない拒否になる。
            return if (key.length in 8..128 && key.all { it.isAsciiLetterOrDigit() || it == '-' || it == '_' }) Secret(key) else null
        }

        private fun Char.isAsciiLetterOrDigit() = this in 'a'..'z' || this in 'A'..'Z' || this in '0'..'9'
    }
}
