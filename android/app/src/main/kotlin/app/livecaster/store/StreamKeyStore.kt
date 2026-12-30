package app.livecaster.store

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import app.livecaster.core.youtube.Secret
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.InvalidKeyException
import java.security.KeyStore
import java.security.ProviderException
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** 暗号の鍵の出どころ。試験では JVM の鍵に差し替える。 */
fun interface SecretKeySource {
    /** 無ければ作る。 */
    fun key(): SecretKey
}

/** 端末の外へ取り出せない鍵（Android Keystore）。 */
class AndroidKeystoreKey(private val alias: String) : SecretKeySource {
    override fun key(): SecretKey {
        val store = KeyStore.getInstance(PROVIDER).apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        val spec = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER).apply { init(spec) }.generateKey()
    }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
    }
}

/**
 * 配信キーの置き場（仕様8章）。暗号化した1ファイルだけに書く。
 * [file] は `noBackupFilesDir` の下に置く（クラウドの控えと機種変更の対象外にするため）。
 */
class StreamKeyStore(
    private val file: File,
    private val keySource: SecretKeySource,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    private val mutex = Mutex()
    private val saved = MutableStateFlow(file.exists())

    /** 保存してあるか。画面はこれだけを見て、中身は出さない。 */
    val hasKey: StateFlow<Boolean> = saved.asStateFlow()

    /**
     * 解けなければ null。もう一度入れてもらう。
     * 壊れている・鍵が失われたと分かるときだけ消す（Keystore の一時的な失敗で、入れた配信キーを失わないように）。
     */
    suspend fun load(): Secret? = mutex.withLock {
        withContext(io) {
            if (!file.exists()) return@withContext null
            try {
                val bytes = file.readBytes()
                val ivSize = bytes.first().toInt()
                val cipher = Cipher.getInstance(TRANSFORMATION)
                cipher.init(
                    Cipher.DECRYPT_MODE,
                    keySource.key(),
                    GCMParameterSpec(TAG_BITS, bytes, 1, ivSize),
                )
                Secret(cipher.doFinal(bytes, 1 + ivSize, bytes.size - 1 - ivSize).decodeToString())
            } catch (_: IOException) {
                null
            } catch (_: AEADBadTagException) {
                discard()
            } catch (_: InvalidKeyException) {
                discard()
            } catch (_: GeneralSecurityException) {
                null
            } catch (_: ProviderException) {
                null
            } catch (_: RuntimeException) {
                // 空・途中で切れたファイル。
                discard()
            }
        }
    }

    /** 保存できなければ false。 */
    suspend fun save(key: Secret): Boolean = mutex.withLock {
        withContext(io) {
            try {
                val cipher = Cipher.getInstance(TRANSFORMATION)
                cipher.init(Cipher.ENCRYPT_MODE, keySource.key())
                val body = cipher.doFinal(key.value.encodeToByteArray())
                file.parentFile?.mkdirs()
                val temporary = File(file.path + ".tmp")
                temporary.writeBytes(byteArrayOf(cipher.iv.size.toByte()) + cipher.iv + body)
                if (!temporary.renameTo(file)) throw IOException("置き換えられない")
                saved.value = true
                true
            } catch (_: IOException) {
                false
            } catch (_: GeneralSecurityException) {
                false
            } catch (_: ProviderException) {
                false
            }
        }
    }

    suspend fun clear() = mutex.withLock { withContext(io) { discard() } }

    private fun discard(): Secret? {
        file.delete()
        saved.value = false
        return null
    }

    companion object {
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val TAG_BITS = 128

        /** 貼り付けたときに混ざる空白と改行を落とす。使えない形なら null。 */
        fun normalize(input: String): Secret? {
            val key = input.trim()
            // YouTube のキーは英数字とハイフン。余計な字が混ざったまま送ると、理由の分からない拒否になる。
            return if (key.length in 8..128 && key.all { it.isAsciiLetterOrDigit() || it == '-' || it == '_' }) Secret(key) else null
        }

        private fun Char.isAsciiLetterOrDigit() = this in 'a'..'z' || this in 'A'..'Z' || this in '0'..'9'
    }
}
