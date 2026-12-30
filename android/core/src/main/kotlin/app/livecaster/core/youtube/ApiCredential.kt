package app.livecaster.core.youtube

/** 要求に付ける認可。 */
sealed interface ApiCredential {
    /** ログインした利用者として呼ぶ。 */
    class User(val session: AuthSession) : ApiCredential

    /**
     * ログインなしで、公開の情報だけを読む。鍵はこのアプリに割り当てられたものを使う（利用者に鍵を入れさせない。YouTube の開発者規約）。
     *
     * [headers] は、鍵をアプリに限定したときに要るもの。Android は `X-Android-Package`・`X-Android-Cert`、
     * iOS は `X-Ios-Bundle-Identifier`。
     */
    class Key(val key: Secret, val headers: Map<String, String> = emptyMap()) : ApiCredential
}

/** 認可の見出しと、401 で拒まれたときに知らせる先。 */
internal class Authorization(val headers: Map<String, String>, private val onRejected: () -> Unit) {
    fun rejected() = onRejected()
}

/** 鍵は URL に書かず見出しで送る。URL は、途中の機器や例外の文に残りやすいため。 */
internal suspend fun ApiCredential.authorize(): Authorization = when (this) {
    is ApiCredential.User -> {
        val token = session.accessToken()
        Authorization(mapOf("Authorization" to "Bearer ${token.value}")) { session.invalidate(token) }
    }
    is ApiCredential.Key -> Authorization(headers + ("X-Goog-Api-Key" to key.value)) {}
}
