package app.livecaster.store

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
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

/** 暗号化して1つのファイルに置く（AES-GCM）。スレッドと順番は、使う側が守る。 */
class SealedFile(private val file: File, private val keySource: SecretKeySource) {
    sealed interface Content {
        /** [toString] に中身を出さない。 */
        class Opened(val bytes: ByteArray) : Content

        data object Absent : Content

        /** いまは解けないが、あとで解けるかもしれない（Keystore の一時的な失敗・読み取りの失敗）。消さない。 */
        data object Unavailable : Content

        /** 壊れている・鍵が失われた。もう解けない。 */
        data object Lost : Content
    }

    val exists: Boolean get() = file.exists()

    fun read(): Content {
        if (!file.exists()) return Content.Absent
        return try {
            val bytes = file.readBytes()
            val ivSize = bytes.first().toInt()
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, keySource.key(), GCMParameterSpec(TAG_BITS, bytes, 1, ivSize))
            Content.Opened(cipher.doFinal(bytes, 1 + ivSize, bytes.size - 1 - ivSize))
        } catch (_: IOException) {
            Content.Unavailable
        } catch (_: AEADBadTagException) {
            Content.Lost
        } catch (_: InvalidKeyException) {
            Content.Lost
        } catch (_: GeneralSecurityException) {
            Content.Unavailable
        } catch (_: ProviderException) {
            Content.Unavailable
        } catch (_: RuntimeException) {
            // 空・途中で切れたファイル。
            Content.Lost
        }
    }

    /** 書けなければ false で、前の中身が残る。 */
    fun write(content: ByteArray): Boolean {
        val temporary = File(file.path + ".tmp")
        return try {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, keySource.key())
            val body = cipher.doFinal(content)
            file.parentFile?.mkdirs()
            temporary.outputStream().use {
                it.write(byteArrayOf(cipher.iv.size.toByte()) + cipher.iv + body)
                // 置き換えの方だけが先にディスクへ届いて、中身が空になるのを防ぐ。
                it.fd.sync()
            }
            if (!temporary.renameTo(file)) throw IOException("置き換えられない")
            true
        } catch (_: IOException) {
            temporary.delete()
            false
        } catch (_: GeneralSecurityException) {
            false
        } catch (_: ProviderException) {
            false
        }
    }

    fun delete() {
        file.delete()
    }

    private companion object {
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val TAG_BITS = 128
    }
}
