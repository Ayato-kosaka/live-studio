package app.livecaster.core.youtube

import app.livecaster.core.Clock
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.IOException
import java.net.URLEncoder

object YouTubeScopes {
    /** 配信枠・コメントの読み書きの両方。これ1つで足りるので、ほかは求めない。 */
    const val MANAGE: String = "https://www.googleapis.com/auth/youtube.force-ssl"
}

/** ログイン画面で利用者が許可した結果。 */
data class OAuthGrant(
    val accessToken: Secret,
    /** 切れる時刻（壁時計のミリ秒）。分からなければ null にし、401 が返るまで使う。 */
    val expiresAtMs: Long? = null,
    /** 更新用。Android の公式の部品は渡してこないので null（[OAuthProvider] が部品に頼んで取り直す）。 */
    val refreshToken: Secret? = null,
    /** 実際に許可された範囲。利用者は一部だけ外せる。分からなければ空。 */
    val scopes: Set<String> = emptySet(),
)

/** 許可の保管。実装は OS の鍵の置き場で暗号化する（[AuthSession] の約束）。読めない・壊れているなら null を返す。 */
interface GrantStore {
    fun load(): OAuthGrant?

    fun save(grant: OAuthGrant)

    fun clear()
}

/**
 * 許可の更新と取り消し。
 *
 * - Android: app の側で、Google Identity の `AuthorizationClient` を画面を出さずに呼び直す実装を作る
 * - 更新用の認可を持つ場合（iOS の標準ブラウザなど）: [GoogleTokenEndpoint]
 */
interface OAuthProvider {
    /**
     * 新しい認可を返す。[rejected] が true なら、[previous] は期限の前に拒まれている（部品が覚えている古い値を捨ててから取り直す）。
     * 利用者の操作がもう一度要るなら [LiveApiError.UNAUTHORIZED]、回線などの一時的な失敗なら [LiveApiError.TRANSIENT] で投げる。
     */
    suspend fun refresh(previous: OAuthGrant, rejected: Boolean): OAuthGrant

    suspend fun revoke(grant: OAuthGrant)
}

/** [AuthSession] の実装。ログイン画面が終わったら、app が [onGranted] に結果を渡す。 */
class OAuthSession(
    private val provider: OAuthProvider,
    private val store: GrantStore,
    private val clock: Clock,
) : AuthSession {
    private val lock = Any()
    private var grant: OAuthGrant? = store.load()
    private var rejected = false

    /** ログイン・ログアウトのたびに増える。更新を待つ間に利用者がログアウトしたとき、届いた結果を捨てるため。 */
    private var generation = 0

    private val refreshing = Mutex()

    /** 更新を試した回数と、最後の失敗。待っていた呼び出しが、同じ失敗をもう一度取りに行かないため。 */
    @Volatile private var attempts = 0
    private var lastFailure: LiveApiException? = null

    private val _state = MutableStateFlow(if (grant == null) AuthState.SIGNED_OUT else AuthState.SIGNED_IN)
    override val state: StateFlow<AuthState> = _state.asStateFlow()

    /** 配信に要る範囲が外されていたら、受け取らずに [LiveApiError.FORBIDDEN]（画面で、許可がもう一度要ることを伝える）。 */
    fun onGranted(result: OAuthGrant) {
        if (result.scopes.isNotEmpty() && YouTubeScopes.MANAGE !in result.scopes) {
            throw LiveApiException(LiveApiError.FORBIDDEN, "insufficientScope")
        }
        synchronized(lock) {
            generation++
            keep(result)
        }
    }

    private fun keep(result: OAuthGrant) {
        grant = result
        rejected = false
        store.save(result)
        _state.value = AuthState.SIGNED_IN
    }

    override suspend fun accessToken(): Secret {
        fresh()?.let { return it }
        val seen = attempts
        return refreshing.withLock {
            fresh() ?: run {
                lastFailure?.takeIf { attempts != seen }?.let { throw it }
                refresh()
            }
        }
    }

    private fun fresh(): Secret? = synchronized(lock) {
        val now = grant ?: throw signedOut()
        now.accessToken.takeIf { !rejected && msLeft(now) > REFRESH_BEFORE_MS }
    }

    private fun msLeft(grant: OAuthGrant): Long = grant.expiresAtMs?.minus(clock.epochMs()) ?: Long.MAX_VALUE

    private suspend fun refresh(): Secret {
        val (before, wasRejected, startedAt) = synchronized(lock) { Triple(grant ?: throw signedOut(), rejected, generation) }
        lastFailure = null
        try {
            val renewed = provider.refresh(before, wasRejected)
            return synchronized(lock) {
                if (generation != startedAt) return@synchronized (grant ?: throw signedOut()).accessToken
                // Google は、更新のときに更新用の認可を返し直さないことがある。
                keep(renewed.copy(refreshToken = renewed.refreshToken ?: before.refreshToken))
                renewed.accessToken
            }
        } catch (e: LiveApiException) {
            // 早めの更新に失敗しただけなら、まだ使える今の認可で続ける。
            if (e.error != LiveApiError.UNAUTHORIZED && !wasRejected && msLeft(before) > 0) return before.accessToken
            lastFailure = e
            if (e.error == LiveApiError.UNAUTHORIZED) {
                synchronized(lock) {
                    if (generation == startedAt) forget(AuthState.EXPIRED)
                }
            }
            throw e
        } finally {
            attempts++
        }
    }

    private fun forget(next: AuthState) {
        generation++
        grant = null
        rejected = false
        store.clear()
        _state.value = next
    }

    override fun invalidate(token: Secret) {
        synchronized(lock) {
            if (grant?.accessToken == token) rejected = true
        }
    }

    override suspend fun signOut() {
        val old = synchronized(lock) { grant.also { forget(AuthState.SIGNED_OUT) } } ?: return
        try {
            provider.revoke(old)
        } catch (e: CancellationException) {
            throw e
        } catch (_: LiveApiException) {
            // 端末の分は消えている。Google 側に残っても、利用者は自分のアカウントの画面から消せる。
        }
    }

    private fun signedOut() = LiveApiException(LiveApiError.UNAUTHORIZED, "signedOut")

    private companion object {
        /** 期限のこれだけ前に取り直す。長い要求の途中で切れないように。 */
        const val REFRESH_BEFORE_MS = 5 * 60_000L
    }
}

/**
 * Google の認可の口を直接呼ぶ [OAuthProvider]。更新用の認可を持つときに使う。
 * スマートフォンのアプリは秘密を持てないので、clientSecret は使わない（Google の「installed app」の流れ）。
 */
class GoogleTokenEndpoint(
    private val transport: HttpTransport,
    private val clientId: String,
    private val clock: Clock,
    private val origin: String = "https://oauth2.googleapis.com",
) : OAuthProvider {
    override suspend fun refresh(previous: OAuthGrant, rejected: Boolean): OAuthGrant {
        val refreshToken = previous.refreshToken ?: throw LiveApiException(LiveApiError.UNAUTHORIZED, "noRefreshToken")
        val askedAt = clock.epochMs()
        val (status, text) = post(
            "/token",
            "grant_type" to "refresh_token", "client_id" to clientId, "refresh_token" to refreshToken.value,
        )
        if (status !in 200..299) throw failure(status, text)
        val reply = parseJsonObject(text) ?: throw YouTubeHttp.malformed()
        return OAuthGrant(
            accessToken = Secret(reply.text("access_token") ?: throw YouTubeHttp.malformed()),
            expiresAtMs = reply.text("expires_in")?.toLongOrNull()?.let { askedAt + it * 1_000 },
            refreshToken = reply.text("refresh_token")?.let(::Secret),
            scopes = reply.text("scope")?.split(' ')?.toSet() ?: previous.scopes,
        )
    }

    override suspend fun revoke(grant: OAuthGrant) {
        val (status, text) = post("/revoke", "token" to (grant.refreshToken ?: grant.accessToken).value)
        if (status !in 200..299) throw failure(status, text)
    }

    /** `invalid_grant` は、利用者が許可を取り消した・期限が切れたとき。もう一度ログインするしかない。 */
    private fun failure(status: Int, text: String): LiveApiException {
        val failure = parseFailure(status, text)
        val error = if (failure.reason in setOf("invalid_grant", "unauthorized_client")) LiveApiError.UNAUTHORIZED else failure.toLiveApiError()
        return LiveApiException(error, failure.reason ?: "http$status")
    }

    private suspend fun post(path: String, vararg form: Pair<String, String>): Pair<Int, String> {
        val body = form.joinToString("&") { (name, value) -> "$name=${URLEncoder.encode(value, Charsets.UTF_8.name())}" }
        val request = HttpRequest(HttpMethod.POST, origin + path, body = body, contentType = "application/x-www-form-urlencoded")
        return try {
            transport.execute(request) { it.status to it.bodyText() }
        } catch (e: CancellationException) {
            throw e
        } catch (e: IOException) {
            throw LiveApiException(LiveApiError.TRANSIENT, "network", cause = e)
        }
    }
}
