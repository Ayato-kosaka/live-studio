package app.livecaster.auth

import android.accounts.Account
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.IntentSender
import app.livecaster.core.youtube.AuthSession
import app.livecaster.core.youtube.AuthState
import app.livecaster.core.youtube.LiveApiError
import app.livecaster.core.youtube.LiveApiException
import app.livecaster.core.youtube.Secret
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.ClearTokenRequest
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.google.android.gms.common.api.Scope
import com.google.android.gms.tasks.Task
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** ログイン画面を開いた結果。 */
sealed interface SignInStep {
    data object Done : SignInStep

    /** 利用者の同意が要る。画面が [sender] を開き、結果を [SignInSession.finishSignIn] に渡す。 */
    data class NeedsConsent(val sender: IntentSender) : SignInStep

    data object Unavailable : SignInStep
}

/** 画面からログインを始められる [AuthSession]。 */
interface SignInSession : AuthSession {
    /** ログインを始める。前に同意していれば、画面を出さずに終わる。 */
    suspend fun beginSignIn(): SignInStep

    /** 使うアカウントを選び直す。選び終えるまでは、いまのログインのまま。 */
    suspend fun beginSwitch(): SignInStep

    /** 同意の画面から戻ったときに呼ぶ。やめた・断ったら false。 */
    fun finishSignIn(resultCode: Int, data: Intent?): Boolean
}

/**
 * Google ログイン（F-02）。Google Identity の AuthorizationClient に任せる。
 *
 * 更新用の認可は受け取らない。期限の切れた認可は Google Play 開発者サービスが端末の中で取り直すので、アプリは
 * 「ログインしているか」だけを覚え、認可はメモリにだけ持つ。
 */
class GoogleAuthSession(context: Context, directory: File) : SignInSession {
    private val client = Identity.getAuthorizationClient(context.applicationContext)
    private val marker = File(directory, "signed-in")
    private val mutex = Mutex()

    private val current = MutableStateFlow(if (marker.exists()) AuthState.SIGNED_IN else AuthState.SIGNED_OUT)
    override val state: StateFlow<AuthState> = current.asStateFlow()

    @Volatile
    private var token: Secret? = null

    @Volatile
    private var rejected: Secret? = null

    override suspend fun beginSignIn(): SignInStep = begin(request())

    override suspend fun beginSwitch(): SignInStep = begin(
        AuthorizationRequest.builder().setRequestedScopes(SCOPES).setPrompt(AuthorizationRequest.Prompt.SELECT_ACCOUNT).build(),
    )

    private suspend fun begin(request: AuthorizationRequest): SignInStep = mutex.withLock {
        try {
            val result = client.authorize(request).await()
            val consent = result.pendingIntent
            if (result.hasResolution() && consent != null) {
                SignInStep.NeedsConsent(consent.intentSender)
            } else {
                if (accept(result)) SignInStep.Done else SignInStep.Unavailable
            }
        } catch (_: ApiException) {
            SignInStep.Unavailable
        }
    }

    override fun finishSignIn(resultCode: Int, data: Intent?): Boolean {
        if (resultCode != Activity.RESULT_OK || data == null) return false
        return try {
            accept(client.getAuthorizationResultFromIntent(data))
        } catch (_: ApiException) {
            false
        }
    }

    override suspend fun accessToken(): Secret = mutex.withLock {
        token?.let { return@withLock it }
        if (current.value == AuthState.SIGNED_OUT) throw LiveApiException(LiveApiError.UNAUTHORIZED)
        try {
            rejected?.let { old ->
                client.clearToken(ClearTokenRequest.builder().setToken(old.value).build()).await()
                rejected = null
            }
            val result = client.authorize(request()).await()
            if (result.hasResolution() || !accept(result)) {
                current.value = AuthState.EXPIRED
                throw LiveApiException(LiveApiError.UNAUTHORIZED)
            }
            checkNotNull(token)
        } catch (e: ApiException) {
            when (e.statusCode) {
                CommonStatusCodes.NETWORK_ERROR, CommonStatusCodes.TIMEOUT, CommonStatusCodes.INTERNAL_ERROR ->
                    throw LiveApiException(LiveApiError.TRANSIENT)
                else -> {
                    current.value = AuthState.EXPIRED
                    throw LiveApiException(LiveApiError.UNAUTHORIZED)
                }
            }
        }
    }

    override fun invalidate(token: Secret) {
        if (this.token == token) {
            this.token = null
            rejected = token
        }
    }

    override suspend fun signOut() = mutex.withLock {
        val last = token ?: silentToken()
        token = null
        rejected = null
        withContext(Dispatchers.IO) { marker.delete() }
        current.value = AuthState.SIGNED_OUT
        if (last != null) {
            try {
                client.clearToken(ClearTokenRequest.builder().setToken(last.value).build()).await()
            } catch (_: ApiException) {
                // 端末の分はもう消えている。
            }
            revoke(last)
        }
    }

    /** 取り消しに使う認可。画面を出さずに取れなければあきらめる。 */
    private suspend fun silentToken(): Secret? = try {
        client.authorize(request()).await().takeUnless { it.hasResolution() }?.accessToken?.let(::Secret)
    } catch (_: ApiException) {
        null
    }

    private fun accept(result: AuthorizationResult): Boolean {
        val value = result.accessToken ?: return false
        // 同意の画面で YouTube の許可だけ外せるので、戻ってきた範囲を見る。
        if (SCOPE !in result.grantedScopes) return false
        marker.parentFile?.mkdirs()
        // 画面を出さずに取り直すとき、切り替えたあとのアカウントを使うため。分からなければ端末の選び方に任せる。
        marker.writeText(accountOf(result).orEmpty())
        token = Secret(value)
        current.value = AuthState.SIGNED_IN
        return true
    }

    @Suppress("DEPRECATION") // ほかに、選ばれたアカウントを受け取る口が無い。
    private fun accountOf(result: AuthorizationResult): String? = result.toGoogleSignInAccount()?.email

    private fun request(): AuthorizationRequest {
        val builder = AuthorizationRequest.builder().setRequestedScopes(SCOPES)
        val name = try {
            marker.readText()
        } catch (_: IOException) {
            ""
        }
        if (name.isNotBlank()) builder.setAccount(Account(name, "com.google"))
        return builder.build()
    }

    /** Google の側の許可も取り消す。通信に失敗しても、端末からは消えている。 */
    private suspend fun revoke(token: Secret) = withContext(Dispatchers.IO) {
        try {
            val connection = URL("https://oauth2.googleapis.com/revoke").openConnection() as HttpURLConnection
            try {
                connection.requestMethod = "POST"
                connection.connectTimeout = 5_000
                connection.readTimeout = 5_000
                connection.doOutput = true
                connection.outputStream.use {
                    it.write("token=${URLEncoder.encode(token.value, "UTF-8")}".encodeToByteArray())
                }
                connection.responseCode
            } finally {
                connection.disconnect()
            }
        } catch (_: IOException) {
            // 圏外など。利用者は Google アカウントの画面からも外せる。
        }
    }

    private companion object {
        /** 配信枠の操作・コメントの読み書き・追放の全部に要る。 */
        const val SCOPE = "https://www.googleapis.com/auth/youtube.force-ssl"
        val SCOPES = listOf(Scope(SCOPE))
    }
}

private suspend fun <T> Task<T>.await(): T = suspendCancellableCoroutine { continuation ->
    addOnCompleteListener { task ->
        val error = task.exception
        when {
            task.isCanceled -> continuation.cancel()
            error != null -> continuation.resumeWithException(error)
            else -> continuation.resume(task.result)
        }
    }
}
