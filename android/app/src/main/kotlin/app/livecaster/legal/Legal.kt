package app.livecaster.legal

import android.content.res.AssetManager
import androidx.datastore.core.DataStore
import app.livecaster.core.LiveCasterJson
import app.livecaster.store.AppSettings
import app.livecaster.store.save
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
enum class LegalKind {
    @SerialName("title") TITLE,
    @SerialName("heading") HEADING,
    @SerialName("subheading") SUBHEADING,
    @SerialName("text") TEXT,
    @SerialName("item") ITEM,
}

@Serializable
data class LegalSpan(val text: String, val url: String? = null, val bold: Boolean = false)

@Serializable
data class LegalBlock(val kind: LegalKind, val spans: List<LegalSpan>)

enum class LegalDocument(val title: String) { PRIVACY("プライバシーポリシー"), TERMS("利用規約") }

/** プライバシーポリシーと利用規約。圏外でも、公開のページが無くても読めるように、本文を端末の中に持つ。中身は `legal/legal.json`（両 OS で同じ）。 */
@Serializable
data class Legal(
    /** 扱う情報や使いみちが増えたら上がる。上がったら、同意を取り直す。 */
    val version: Int,
    /** 前の版からの違い。取り直すときに見せる。 */
    val changes: String = "",
    /** 公開のページ。まだ無ければ空。 */
    val privacyUrl: String = "",
    val termsUrl: String = "",
    val privacy: List<LegalBlock>,
    val terms: List<LegalBlock>,
) {
    fun blocks(document: LegalDocument): List<LegalBlock> = if (document == LegalDocument.PRIVACY) privacy else terms

    fun url(document: LegalDocument): String? = (if (document == LegalDocument.PRIVACY) privacyUrl else termsUrl).ifBlank { null }

    companion object {
        fun read(assets: AssetManager): Legal =
            assets.open("legal.json").use { LiveCasterJson.decodeFromString(serializer(), it.readBytes().decodeToString()) }
    }
}

/** ほかの会社の、決まったページ。 */
object OfficialPages {
    const val YOUTUBE = "https://www.youtube.com/"
    const val YOUTUBE_TERMS = "https://www.youtube.com/t/terms"

    /** 端末から送るボタンのそばに出すよう、YouTube API の利用規約 9.1 が決めている URL。 */
    const val YOUTUBE_MOBILE_TERMS = "https://m.youtube.com/terms"
    const val GOOGLE_PRIVACY = "https://www.google.com/policies/privacy"

    /** Google アカウントで、アプリへの許可を取り消すところ。 */
    const val GOOGLE_PERMISSIONS = "https://security.google.com/settings/security/permissions"
}

/** プライバシーポリシーと利用規約への同意。同意するまで、カメラにも通信にも触らない。 */
class Consent(private val settings: DataStore<AppSettings>, private val version: Int) {
    /** 端末の空きが無くて残せなくても、開いているあいだは使えるようにする。次に開いたときに、もう一度聞く。 */
    private val now = MutableStateFlow(false)

    val given: Flow<Boolean> = combine(settings.data, now) { saved, now -> now || saved.consentVersion >= version }.distinctUntilChanged()

    suspend fun give() {
        settings.save { it.copy(consentVersion = version) }
        now.value = true
    }

    suspend fun await() {
        given.first { it }
    }
}
