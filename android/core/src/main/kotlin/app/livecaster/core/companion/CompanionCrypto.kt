package app.livecaster.core.companion

import java.security.GeneralSecurityException
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * リモコン（F-19）の鍵の作り方。iPhone と同じ計算で、`testdata/companion/handshake.json` の値で合わせる。
 * 手順の全体は `docs/companion-protocol.md`。
 */
internal object CompanionCrypto {
    const val KEY_BYTES = 32
    const val NONCE_BYTES = 16
    const val SALT_BYTES = 16

    /** 盗み聞きした相手が、合言葉を総当たりで確かめるのを遅くする回数。 */
    const val ITERATIONS = 100_000

    /** 打ち間違えやすい 0・O・1・I・L は使わない。 */
    private const val LETTERS = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
    const val CODE_LENGTH = 8

    fun newCode(random: SecureRandom): String = String(CharArray(CODE_LENGTH) { LETTERS[random.nextInt(LETTERS.length)] })

    /** 打ち込まれた合言葉。小文字・空白・区切りの線は許す。合言葉の形でなければ null。 */
    fun normalizeCode(input: String): String? = input.uppercase()
        .filterNot { it.isWhitespace() || it == '-' }
        .takeIf { it.length == CODE_LENGTH && it.all(LETTERS::contains) }

    /** 合言葉から、鍵の元を作る。わざと重い（1回で済ませ、合言葉が変わるまで使い回す）。 */
    fun stretch(code: String, salt: ByteArray, iterations: Int): ByteArray =
        SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(PBEKeySpec(code.toCharArray(), salt, iterations, KEY_BYTES * 8)).encoded

    /** HKDF-SHA256（RFC 5869）で32バイト。 */
    fun derive(secret: ByteArray, salt: ByteArray, info: String): ByteArray {
        val extracted = hmac(salt, secret)
        return hmac(extracted, info.encodeToByteArray() + 1)
    }

    private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(data)
}

/** 1回の接続で使う鍵。両方の乱数を混ぜるので、前の接続の中身を送り直しても通らない。 */
internal class CompanionKeys(secret: ByteArray, hostNonce: ByteArray, remoteNonce: ByteArray) {
    private val salt = hostNonce + remoteNonce
    private val derive = { name: String -> CompanionCrypto.derive(secret, salt, "live-caster companion v1 $name") }

    /** 合言葉を知っていることの証明。相手に見せるので、向きごとに別のものにする。 */
    val remoteProof = derive("remote proof")
    val hostProof = derive("host proof")
    val remoteKey = derive("remote key")
    val hostKey = derive("host key")
}

/** 片方の向きの暗号（AES-256-GCM）。同じ番号を2度使わないように、番号は自分で数える。1つのスレッドから使う。 */
internal class CompanionCipher(key: ByteArray) {
    private val key = SecretKeySpec(key, "AES")
    private var count = 0L

    fun seal(plain: ByteArray): ByteArray = run(Cipher.ENCRYPT_MODE, plain)

    /** @throws GeneralSecurityException 鍵が違う・書き換えられた・順番が違う。 */
    fun open(sealed: ByteArray): ByteArray = run(Cipher.DECRYPT_MODE, sealed)

    private fun run(mode: Int, data: ByteArray): ByteArray {
        val nonce = ByteArray(12)
        for (i in 0 until 8) nonce[11 - i] = (count shr (8 * i)).toByte()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(mode, key, GCMParameterSpec(TAG_BYTES * 8, nonce))
        return cipher.doFinal(data).also { count++ }
    }

    companion object {
        const val TAG_BYTES = 16
    }
}
