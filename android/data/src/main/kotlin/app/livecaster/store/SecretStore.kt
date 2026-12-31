package app.livecaster.store

import app.livecaster.core.LiveCasterJson
import java.io.File
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * 配信キーのほかの秘密の置き場（仕様8章）: ウィジェットの URL・外部カメラの合言葉・使うアカウント。
 *
 * 名前と値の組を、暗号化した1つのファイルに置く。ファイルを読み書きするので、画面のスレッドから呼ばない。
 * [file] は、クラウドの控えと機種変更の対象外の場所に置く。
 */
class SecretStore(file: File, keySource: SecretKeySource) {
    private val sealed = SealedFile(file, keySource)
    private val lock = Any()
    private var cached: Map<String, String>? = null
    private val cameraKey = MutableStateFlow<String?>(null)

    /** 外部カメラの機器に打ち込む合言葉。まだ作っていない・[load] の前なら null。 */
    val externalCameraKey: StateFlow<String?> = cameraKey.asStateFlow()

    fun load() {
        read(CAMERA_KEY)
    }

    /** 無い・解けないなら null。 */
    fun read(name: String): String? = synchronized(lock) { open()?.get(name) }

    fun names(): Set<String> = synchronized(lock) { open()?.keys.orEmpty() }

    /** [changes] をまとめて残す。値が null なら消す。残せなければ false で、前のまま。 */
    fun change(changes: Map<String, String?>): Boolean = synchronized(lock) {
        // 解けないあいだに書くと、読めなかった分を消してしまう。
        val before = open() ?: return false
        val after = before + changes.mapNotNull { (name, value) -> value?.let { name to it } } - changes.filterValues { it == null }.keys
        if (after == before) return true
        if (after.isEmpty()) sealed.delete() else if (!sealed.write(LiveCasterJson.encodeToString(after).encodeToByteArray())) return false
        accept(after)
        true
    }

    fun write(name: String, value: String?): Boolean = change(mapOf(name to value))

    private fun open(): Map<String, String>? {
        cached?.let { return it }
        return when (val content = sealed.read()) {
            is SealedFile.Content.Opened -> try {
                LiveCasterJson.decodeFromString<Map<String, String>>(content.bytes.decodeToString())
            } catch (_: IllegalArgumentException) {
                emptyMap()
            }
            SealedFile.Content.Absent -> emptyMap()
            // もう解けない。入れ直してもらう。
            SealedFile.Content.Lost -> emptyMap<String, String>().also { sealed.delete() }
            SealedFile.Content.Unavailable -> null
        }?.also(::accept)
    }

    private fun accept(all: Map<String, String>) {
        cached = all
        cameraKey.value = all[CAMERA_KEY]
    }

    companion object {
        const val CAMERA_KEY = "external-camera-key"

        /** Google のアカウントの名前（メールアドレス）。画面を出さずに許可を取り直すときに使う。 */
        const val ACCOUNT = "google-account"

        /** ウィジェットの URL。後ろに、場面と部品の番号が付く。 */
        const val WIDGET = "widget:"
    }
}
